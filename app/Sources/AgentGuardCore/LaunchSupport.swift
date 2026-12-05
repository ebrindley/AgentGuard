import Foundation

/// What the launcher printed, kept small: the last `capacity` lines for the
/// diagnostics view, and only the last protocol error, so a session that runs for
/// days cannot grow the app.
public struct LauncherDiagnostics: Sendable, Equatable {
    public static let capacity = 200
    public static let maxLineLength = 1000

    private var ring: [String] = []
    private var head = 0
    /// The most recent `agent-guard-error:` line. Older ones are not kept.
    public private(set) var lastError: EngineLine?

    public init() {}

    /// Records `line` and returns how it parsed.
    @discardableResult
    public mutating func record(_ line: String) -> EngineLine {
        let parsed = StageParser.parse(line)
        if case .error = parsed { lastError = parsed }
        let kept = line.count > Self.maxLineLength ? String(line.prefix(Self.maxLineLength)) : line
        if ring.count < Self.capacity {
            ring.append(kept)
        } else {
            ring[head] = kept
            head = (head + 1) % Self.capacity
        }
        return parsed
    }

    /// The kept lines, oldest first.
    public var lines: [String] { Array(ring[head...] + ring[..<head]) }

    public var text: String { lines.joined(separator: "\n") }

    /// The newest line that is not empty.
    public var lastLine: String? { lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
}

/// Decides when OpenCode counts as open. The launcher printing `opening` is not
/// enough: a Desktop launch is open once the OpenCode app process exists and was
/// started after Agent Guard began (an older process is not ours); a CLI or V2
/// launch has no app, so it is open once the launcher has kept running for a
/// moment after `opening`. A launch that shows neither within `patience` is
/// reported as still starting, never as protected.
public struct OpenDetector: Sendable, Equatable {
    public enum Mode: Sendable, Equatable { case desktopApp, cli }
    public enum Verdict: Sendable, Equatable { case waiting, open, stillStarting }

    public static let patience: TimeInterval = 60
    public static let cliSettle: TimeInterval = 2

    public let mode: Mode
    public let openingAt: Date

    public init(mode: Mode, openingAt: Date) {
        self.mode = mode
        self.openingAt = openingAt
    }

    public func verdict(now: Date, launcherRunning: Bool, appStartedAfterLaunch: Bool) -> Verdict {
        let waited = now.timeIntervalSince(openingAt)
        switch mode {
        case .desktopApp:
            if appStartedAfterLaunch { return .open }
        case .cli:
            if launcherRunning, waited >= Self.cliSettle { return .open }
        }
        return waited >= Self.patience ? .stillStarting : .waiting
    }

    /// Desktop is expected when the engine reports an OpenCode app; with no answer, assume it.
    public static func mode(for status: EngineStatus?) -> Mode {
        guard let opencode = status?.opencode else { return .desktopApp }
        return opencode.app == nil && opencode.cli != nil ? .cli : .desktopApp
    }
}

/// What to do about the installed engine before launching. An engine too old to
/// answer `status --json` is a pre-native install (from the AppleScript applet):
/// its launcher is never started from the native app, the bundled installer
/// runs first.
public enum EngineAssessment: Sendable, Equatable {
    public enum Reason: Sendable, Equatable { case legacy, older }

    case ready
    case install(Reason)
    /// The engine did not answer in a way that says what it is (busy, timeout).
    case unreadable

    public static func assess(_ result: Result<EngineStatus, any Error>, bundledVersion: String?) -> EngineAssessment {
        switch result {
        case .failure(let error):
            if let engineError = error as? EngineError {
                switch engineError {
                case .timedOut, .notInstalled: return .unreadable
                case .failed(let code, _) where code == "busy": return .unreadable
                default: break
                }
            }
            return .install(.legacy)
        case .success(let status):
            guard let installed = status.version ?? status.tag, !installed.isEmpty else { return .install(.legacy) }
            if let bundledVersion, AGVersion.isOlder(installed, than: bundledVersion) { return .install(.older) }
            return .ready
        }
    }
}

/// Which folders OpenCode may change, in the two terms Access shows. The
/// projects folder is the one Setup added under ALLOW; `project` is the
/// engine's `@project` switch (the folder you open).
public enum ProjectsScope: Sendable, Equatable {
    /// The projects folder is allowed.
    case everything
    /// Only the project that is opened (`@project`).
    case onlyOpened
    /// Neither is on.
    case neither
}

public enum ProjectsFolder {
    /// Without a trailing slash or `.` and `..` parts.
    public static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    public static func isAllowed(_ folder: String, in list: ListResult) -> Bool {
        let target = normalized(folder)
        return list.entries.contains { $0.section == .allow && normalized($0.path) == target }
    }

    /// The remembered folder, else the one ALLOW entry the list has (the one
    /// Setup added), else nil.
    public static func recover(remembered: String?, list: ListResult) -> String? {
        if let remembered, !remembered.isEmpty { return remembered }
        let allowed = list.entries.filter { $0.section == .allow && $0.issue == nil && $0.exists }
        return allowed.count == 1 ? allowed[0].path : nil
    }

    public static func scope(of list: ListResult, folder: String?) -> ProjectsScope {
        let folderAllowed = folder.map { isAllowed($0, in: list) } ?? false
        if folderAllowed { return .everything }
        return list.project ? .onlyOpened : .neither
    }
}

extension EngineClient {
    /// "Only the project I open" removes the projects folder from ALLOW and turns
    /// `@project` on. "Everything in my projects folder" adds the folder to ALLOW
    /// and turns `@project` off. OpenCode Desktop's remembered folders
    /// (`agent-guard app-projects`) are separate and stay allowed either way.
    public func applyProjectsScope(_ scope: ProjectsScope, folder: String, folderAllowed: Bool) async throws {
        switch scope {
        case .onlyOpened:
            if folderAllowed { try await remove(path: folder) }
            try await setProject(true)
        case .everything:
            try await add(.allow, path: folder)
            try await setProject(false)
        case .neither:
            break
        }
    }
}
