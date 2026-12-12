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

/// A running process of the OpenCode app, as the system reports it.
public struct OpenCodeProcess: Sendable, Equatable {
    public var pid: Int32
    /// When it began, when the system says.
    public var started: Date?

    public init(pid: Int32, started: Date? = nil) {
        self.pid = pid
        self.started = started
    }
}

/// Decides when OpenCode counts as open. The launcher printing `opening` is not
/// enough. The engine starts the OpenCode binary directly, outside Launch
/// Services, so the app's launch date is not available; the evidence is a process
/// ID. Before the launch, Agent Guard records the PIDs of OpenCode that were
/// already running (`snapshot`). A Desktop launch is open once a process of the
/// OpenCode bundle exists that is not in that snapshot (or, when it is in it, one
/// that began after the launch, which is a reused PID). Without a snapshot the
/// start time decides. A CLI or V2 launch has no app, so it is open once the
/// launcher has kept running for a moment after `opening`. A launch that shows
/// neither within `patience` is reported as still starting, never as protected.
public struct OpenDetector: Sendable, Equatable {
    public enum Mode: Sendable, Equatable { case desktopApp, cli }
    public enum Verdict: Sendable, Equatable { case waiting, open, stillStarting }

    public static let patience: TimeInterval = 60
    public static let cliSettle: TimeInterval = 2

    public let mode: Mode
    public let openingAt: Date
    /// When the launch began; start times are compared with this.
    public let launchedAt: Date
    /// PIDs of OpenCode before the launch; nil when they could not be listed.
    public let snapshot: Set<Int32>?

    public init(mode: Mode, openingAt: Date, launchedAt: Date? = nil, snapshot: Set<Int32>? = nil) {
        self.mode = mode
        self.openingAt = openingAt
        self.launchedAt = launchedAt ?? openingAt
        self.snapshot = snapshot
    }

    /// True when `process` is not one that was open before the launch.
    public func isNew(_ process: OpenCodeProcess) -> Bool {
        let startedAfterLaunch = process.started.map { $0 >= launchedAt.addingTimeInterval(-1) } ?? false
        guard let snapshot else { return startedAfterLaunch }
        return !snapshot.contains(process.pid) || startedAfterLaunch
    }

    public func newProcesses(in current: [OpenCodeProcess]) -> [OpenCodeProcess] { current.filter(isNew) }

    public func verdict(now: Date, launcherRunning: Bool, current: [OpenCodeProcess]) -> Verdict {
        let waited = now.timeIntervalSince(openingAt)
        switch mode {
        case .desktopApp:
            if !newProcesses(in: current).isEmpty { return .open }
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

    /// The OpenCode processes this launch may stop: new ones that descend from
    /// the launcher's PID through the parent chain, or that were already seen to
    /// (`owned`, matched by PID and start time, for after the launcher has exited
    /// and its children have been reparented). A shared session proves nothing.
    /// One that was open before the launch, or that the user opened meanwhile
    /// from the Dock, is never ours.
    public func ours(
        in current: [OpenCodeProcess], launcher: Int32?, owned: [OpenCodeProcess] = [],
        descends: (Int32, Int32) -> Bool = { ProcessQuery.descends($0, from: $1) }
    ) -> [OpenCodeProcess] {
        guard snapshot != nil else { return [] }
        return newProcesses(in: current).filter { process in
            if let launcher, descends(process.pid, launcher) { return true }
            return owned.contains { $0.pid == process.pid && $0.started == process.started }
        }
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

public enum ProjectsStep: Sendable, Equatable {
    case remove(String)
    case add(String)
    case project(Bool)
}

/// The list commands for a Projects change, and what to tell the user. Built
/// from a fresh `list --json` so that a `list remove`, which removes the path
/// from every section, only ever runs on a folder that is under ALLOW alone.
public struct ProjectsPlan: Sendable, Equatable {
    public var steps: [ProjectsStep] = []
    public var notes: [String] = []
    /// True when the change was refused (the new folder is listed under DENY or
    /// READ ONLY): nothing is changed and the old grant and preference stay.
    public var refused = false
}

/// What running a plan did, in words for the user.
public struct ProjectsOutcome: Sendable, Equatable {
    public var notes: [String]
    public var refused: Bool
}

public enum ProjectsFolder {
    /// The installer writes the resolved --projects path to ALLOW.
    package static func setupPath(_ folder: String) -> String {
        URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
    }

    /// Without a trailing slash or `.` and `..` parts.
    public static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// The sections that list `folder`.
    public static func sections(of folder: String, in list: ListResult) -> Set<ListSection> {
        let target = normalized(folder)
        return Set(list.entries.filter { normalized($0.path) == target }.map(\.section))
    }

    public static func isAllowed(_ folder: String, in list: ListResult) -> Bool {
        sections(of: folder, in: list).contains(.allow)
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

    // MARK: Plans

    private static func name(_ folder: String) -> String { PathDisplay.abbreviated(folder) }

    /// Steps that leave `folder` out of ALLOW without touching another section.
    private static func stopAllowing(_ folder: String, _ list: ListResult, into plan: inout ProjectsPlan) {
        let found = sections(of: folder, in: list)
        guard found.contains(.allow) else { return }
        if found == [.allow] {
            plan.steps.append(.remove(folder))
        } else {
            plan.notes.append("\(name(folder)) is still allowed because it is also listed in another section, so Agent Guard did not remove it.")
        }
    }

    /// Steps that put `folder` under ALLOW. A folder listed only under another
    /// section is left alone: `list add` would move it. Returns false then.
    @discardableResult
    private static func startAllowing(_ folder: String, _ list: ListResult, into plan: inout ProjectsPlan) -> Bool {
        let found = sections(of: folder, in: list)
        if found.contains(.allow) { return true }
        if !found.isEmpty {
            plan.notes.append("\(name(folder)) is listed as blocked or read only, so Agent Guard did not allow it. Change it in the list below.")
            return false
        }
        plan.steps.append(.add(folder))
        return true
    }

    /// "Only the project I open" or "Everything in my projects folder".
    public static func planScope(_ scope: ProjectsScope, folder: String?, list: ListResult) -> ProjectsPlan {
        var plan = ProjectsPlan()
        switch scope {
        case .onlyOpened:
            if let folder {
                stopAllowing(folder, list, into: &plan)
            } else {
                plan.notes.append("Choose your projects folder so Agent Guard can stop allowing all of it.")
            }
            plan.steps.append(.project(true))
        case .everything:
            guard let folder else {
                plan.notes.append("Choose your projects folder first.")
                return plan
            }
            if startAllowing(folder, list, into: &plan) {
                plan.steps.append(.project(false))
            } else {
                plan.steps = []
                plan.refused = true
            }
        case .neither:
            break
        }
        return plan
    }

    /// The projects folder changes: its grant moves with it, in whatever mode
    /// the list is in now. Everything: the old folder leaves ALLOW and the new
    /// one joins it. Only the project I open: neither is left under ALLOW.
    public static func planMove(from old: String?, to new: String, list: ListResult) -> ProjectsPlan {
        var plan = ProjectsPlan()
        if let old, normalized(old) == normalized(new) { return plan }
        switch scope(of: list, folder: old) {
        case .everything:
            // The new grant comes first. If it is refused, the old grant stays.
            guard startAllowing(new, list, into: &plan) else {
                plan.steps = []
                plan.refused = true
                return plan
            }
            if let old { stopAllowing(old, list, into: &plan) }
        case .onlyOpened:
            if let old { stopAllowing(old, list, into: &plan) }
            stopAllowing(new, list, into: &plan)
        case .neither:
            break
        }
        return plan
    }
}

extension EngineClient {
    /// Runs `plan` and returns what to tell the user.
    func perform(_ plan: ProjectsPlan) async throws -> ProjectsOutcome {
        for step in plan.steps {
            switch step {
            case .remove(let path): try await remove(path: path)
            case .add(let path): try await add(.allow, path: path)
            case .project(let on): try await setProject(on)
            }
        }
        return ProjectsOutcome(notes: plan.notes, refused: plan.refused)
    }

    /// Reads the list, then applies a Projects choice. See `ProjectsFolder.planScope`.
    public func applyProjectsScope(_ scope: ProjectsScope, folder: String?) async throws -> ProjectsOutcome {
        try await perform(ProjectsFolder.planScope(scope, folder: folder, list: try await list()))
    }

    /// Reads the list, then moves the projects folder's grant. See `ProjectsFolder.planMove`.
    public func moveProjectsFolder(from old: String?, to new: String) async throws -> ProjectsOutcome {
        try await perform(ProjectsFolder.planMove(from: old, to: new, list: try await list()))
    }
}
