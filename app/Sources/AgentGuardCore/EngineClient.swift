import Foundation

public enum EngineError: Error, LocalizedError, Sendable, Equatable {
    case notInstalled
    case timedOut
    case launch(String)
    /// The engine reported a failure: `{"ok":false,"error":...,"code":...}` or a
    /// non-zero exit.
    case failed(code: String, message: String)
    case badOutput(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "Agent Guard is not installed."
        case .timedOut: "Agent Guard did not answer in time."
        case .launch(let m): "Agent Guard could not run: \(m)"
        case .failed(_, let m): m
        case .badOutput(let m): "Agent Guard sent an answer the app does not understand: \(m)"
        }
    }

    public var code: String? {
        if case .failed(let code, _) = self { return code }
        return nil
    }
}

/// The engine payload inside the app bundle (Contents/Resources/engine).
public struct BundledEngine: Sendable, Equatable {
    public var directory: URL
    public var version: String
    public var installScript: URL
    public var archive: URL
    public var detectScript: URL?

    public static let environment = ["AGENT_GUARD_APP": "1"]

    /// Finds `agent-guard-<V>.tar.gz` and `install.sh` in `resources`.
    public static func locate(in resources: URL) -> BundledEngine? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: resources.path) else { return nil }
        let prefix = "agent-guard-", suffix = ".tar.gz"
        for name in names.sorted() where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let version = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            guard AGVersion.isValid(version) else { continue }
            let install = resources.appending(path: "install.sh")
            guard fm.fileExists(atPath: install.path) else { continue }
            let detect = resources.appending(path: "detect.zsh")
            return BundledEngine(
                directory: resources, version: version, installScript: install,
                archive: resources.appending(path: name),
                detectScript: fm.fileExists(atPath: detect.path) ? detect : nil)
        }
        return nil
    }

    /// Arguments for `/bin/zsh -f`. `projects` is the folder chosen in Setup; an
    /// update of an installed engine passes none.
    public func installArguments(projects: String? = nil) -> [String] {
        var args = ["-f", installScript.path, "--archive", archive.path, "--gui", "--native-app"]
        if let projects { args += ["--projects", projects] }
        return args
    }
}

/// Runs the installed CLI and decodes its JSON. The app holds no policy: every
/// decision comes from the engine's answer.
public struct EngineClient: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = AppPaths()) { self.paths = paths }

    // MARK: Plumbing

    public static let zsh = URL(fileURLWithPath: "/bin/zsh")

    func run(_ args: [String], timeout: TimeInterval) async throws -> ProcessResult {
        guard paths.engineInstalled else { throw EngineError.notInstalled }
        return try await Self.runScript(paths.cli, args, timeout: timeout)
    }

    static func runScript(_ script: URL, _ args: [String], timeout: TimeInterval) async throws -> ProcessResult {
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(zsh, ["-f", script.path] + args, timeout: timeout)
        } catch let ProcessRunnerError.launchFailed(message) {
            throw EngineError.launch(message)
        }
        if result.timedOut { throw EngineError.timedOut }
        return result
    }

    /// Decodes one JSON object from `result`. A failure envelope or an
    /// undecodable answer with a non-zero exit becomes an `EngineError.failed`.
    public static func decode<T: Decodable>(_ type: T.Type, from result: ProcessResult) throws -> T {
        let data = Data(result.stdout.utf8)
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(ErrorEnvelope.self, from: data), envelope.ok == false, let message = envelope.error {
            throw EngineError.failed(code: envelope.code ?? "other", message: message)
        }
        do {
            return try decoder.decode(type, from: data)
        } catch {
            if result.status != 0 {
                let line = result.stderr.split(whereSeparator: \.isNewline).last.map(String.init)
                throw EngineError.failed(code: "other", message: line ?? "Agent Guard exited with status \(result.status).")
            }
            throw EngineError.badOutput(String(describing: error))
        }
    }

    /// Runs a `--json` command. The engine answers code `busy` while the
    /// installer holds its lock, so that answer is retried a few times.
    func json<T: Decodable>(_ type: T.Type, _ args: [String], timeout: TimeInterval = 30, busyRetries: Int = 4) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try Self.decode(type, from: try await run(args + ["--json"], timeout: timeout))
            } catch EngineError.failed(let code, _) where code == "busy" && attempt < busyRetries {
                attempt += 1
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    // MARK: Guard List

    public func list() async throws -> ListResult { try await json(ListResult.self, ["list"]) }

    /// A row edit must identify a single rule. The CLI edits by path across
    /// sections, and the displayed path folds ".." before following links.
    package func edit(_ entry: ListEntry, movingTo section: ListSection?) async throws {
        let current = try await list()
        let matches = current.entries.filter { $0.path == entry.path }
        let spelling = entry.text.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"'")))
            .replacingOccurrences(of: "\\", with: "")
        guard matches == [entry], !spelling.split(separator: "/").contains("..") else {
            throw EngineError.failed(code: "ambiguous-entry", message:
                "This edit could affect a different rule. Edit the line directly in \(PathDisplay.abbreviated(current.path)).")
        }
        if let section { try await add(section, path: entry.path) }
        else { try await remove(path: entry.path) }
    }

    /// Adds `path` to `section`, or moves it there from another section.
    @discardableResult
    public func add(_ section: ListSection, path: String) async throws -> ListChange {
        try await json(ListChange.self, ["list", "add", section.rawValue, path])
    }

    @discardableResult
    public func remove(path: String) async throws -> ListChange {
        try await json(ListChange.self, ["list", "remove", path])
    }

    @discardableResult
    public func setProject(_ on: Bool) async throws -> Acknowledgement {
        try await json(Acknowledgement.self, ["list", "project", on ? "on" : "off"])
    }

    // MARK: Status and updates

    public func status() async throws -> EngineStatus { try await json(EngineStatus.self, ["status"]) }

    public func updateCheck() async throws -> UpdateCheck {
        try await json(UpdateCheck.self, ["update", "--check"], timeout: 30)
    }

    /// `agent-guard update --no-prompt`: updates the engine only. Output is not JSON.
    public func updateEngine() async throws -> ProcessResult {
        try await run(["update", "--no-prompt"], timeout: 600)
    }

    /// `agent-guard update-check on|off`: the engine's own switch, which also
    /// gates OpenCode Desktop updates in app mode. Output is not JSON.
    public func setUpdateCheck(_ on: Bool) async throws {
        let result = try await run(["update-check", on ? "on" : "off"], timeout: 30)
        guard result.status == 0 else {
            let line = result.stderr.split(whereSeparator: \.isNewline).last.map(String.init)
            throw EngineError.failed(code: "other", message: line ?? "Agent Guard exited with status \(result.status).")
        }
    }

    public func detect() async throws -> DetectResult { try await json(DetectResult.self, ["detect"]) }

    public func cloudLogins() async throws -> CloudLogins { try await json(CloudLogins.self, ["cloud-login"]) }

    @discardableResult
    public func setCloudLogin(_ provider: CloudProvider, on: Bool) async throws -> CloudLogins {
        try await json(CloudLogins.self, ["cloud-login", provider.rawValue, on ? "on" : "off"])
    }

    public func doctor() async throws -> DoctorReport { try await json(DoctorReport.self, ["doctor"], timeout: 120) }

    // MARK: First run

    /// Setup runs the bundled detector, which needs no installed engine.
    public static func detect(script: URL) async throws -> DetectResult {
        try decode(DetectResult.self, from: try await runScript(script, ["--json"], timeout: 30))
    }

    // MARK: Launcher

    public static func launcherEnvironment(autoUpdate: Bool) -> [String: String] {
        var env = ["AGENT_GUARD_APP": "1"]
        if autoUpdate { env["AGENT_GUARD_APP_AUTO_UPDATE"] = "1" }
        return env
    }

    /// `--project PATH` for each folder, one literal argument each.
    public static func launcherArguments(projects: [String]) -> [String] {
        projects.flatMap { ["--project", $0] }
    }

    /// `opencode-gui --project-query`: "ask" when a first folder is needed.
    public func projectQuery() async -> String {
        guard paths.engineInstalled else { return "go" }
        let result = try? await ProcessRunner.run(
            paths.launcher, ["--project-query"], environment: Self.launcherEnvironment(autoUpdate: false), timeout: 15)
        let answer = result?.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer == "ask" ? "ask" : "go"
    }
}
