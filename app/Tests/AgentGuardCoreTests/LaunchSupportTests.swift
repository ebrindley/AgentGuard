import Foundation
import Testing
@testable import AgentGuardCore

// The testing macros treat a call on a local value as non-mutating, so mutating
// calls go through these helpers.
private func record(_ d: inout LauncherDiagnostics, _ line: String) { d.record(line) }

@Suite struct LauncherDiagnosticsTests {
    @Test func keepsOnlyTheLastTwoHundredLinesInOrder() {
        var d = LauncherDiagnostics()
        for i in 1...450 { record(&d, "line \(i)") }
        #expect(d.lines.count == LauncherDiagnostics.capacity)
        #expect(d.lines.first == "line 251")
        #expect(d.lines.last == "line 450")
        #expect(d.lastLine == "line 450")
    }

    @Test func keepsOnlyTheLastProtocolError() {
        var d = LauncherDiagnostics()
        record(&d, "agent-guard-error: update-failed: first")
        for _ in 0..<1000 { record(&d, "agent-guard-error: other: noise") }
        record(&d, "agent-guard-error: opencode-running: last")
        #expect(d.lastError == .error(code: .openCodeRunning, message: "last"))
        #expect(d.lines.count == LauncherDiagnostics.capacity)
        #expect(!d.lines.contains { $0.contains("first") })
    }

    @Test func longLinesAreCut() {
        var d = LauncherDiagnostics()
        record(&d, String(repeating: "x", count: 50_000))
        #expect(d.lines[0].count == LauncherDiagnostics.maxLineLength)
    }

    @Test func stageLinesParseAndStayInTheRing() {
        var d = LauncherDiagnostics()
        #expect(d.record("agent-guard-stage: opening") == .stage("opening"))
        #expect(d.lines == ["agent-guard-stage: opening"])
        #expect(d.lastError == nil)
    }
}

@Suite struct OpenDetectorTests {
    let t0 = Date(timeIntervalSince1970: 1000)

    @Test func desktopIsOpenOnlyWhenTheAppProcessIsOurs() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0)
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: true, appStartedAfterLaunch: false) == .waiting)
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: true, appStartedAfterLaunch: true) == .open)
    }

    @Test func desktopNeverBecomesOpenOnATimeout() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0)
        #expect(d.verdict(now: t0.addingTimeInterval(59), launcherRunning: true, appStartedAfterLaunch: false) == .waiting)
        #expect(d.verdict(now: t0.addingTimeInterval(60), launcherRunning: true, appStartedAfterLaunch: false) == .stillStarting)
        #expect(d.verdict(now: t0.addingTimeInterval(600), launcherRunning: true, appStartedAfterLaunch: false) == .stillStarting)
        // It can still open later.
        #expect(d.verdict(now: t0.addingTimeInterval(600), launcherRunning: true, appStartedAfterLaunch: true) == .open)
    }

    @Test func cliIsOpenWhenTheLauncherKeepsRunningAfterOpening() {
        let d = OpenDetector(mode: .cli, openingAt: t0)
        #expect(d.verdict(now: t0.addingTimeInterval(1), launcherRunning: true, appStartedAfterLaunch: false) == .waiting)
        #expect(d.verdict(now: t0.addingTimeInterval(2), launcherRunning: true, appStartedAfterLaunch: false) == .open)
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: false, appStartedAfterLaunch: false) == .waiting)
    }

    @Test func modeFollowsTheEnginesOpenCodeReport() {
        func status(app: String?, cli: String?) -> EngineStatus {
            EngineStatus(ok: true, opencode: OpenCodeStatus(cli: cli, cliVersion: nil, app: app, appVersion: nil, appRunning: false))
        }
        #expect(OpenDetector.mode(for: nil) == .desktopApp)
        #expect(OpenDetector.mode(for: status(app: "/Applications/OpenCode.app", cli: "/usr/bin/opencode")) == .desktopApp)
        #expect(OpenDetector.mode(for: status(app: nil, cli: "/usr/bin/opencode")) == .cli)
        #expect(OpenDetector.mode(for: status(app: nil, cli: nil)) == .desktopApp)
    }
}

@Suite struct EngineAssessmentTests {
    private func status(_ version: String?, tag: String? = nil) -> EngineStatus {
        EngineStatus(ok: true, version: version, tag: tag)
    }

    @Test func aCurrentEngineIsReady() {
        #expect(EngineAssessment.assess(.success(status("2026.12.5")), bundledVersion: "2026.12.5") == .ready)
        #expect(EngineAssessment.assess(.success(status("2026.12.6")), bundledVersion: "2026.12.5") == .ready)
        #expect(EngineAssessment.assess(.success(status("2026.12.5")), bundledVersion: nil) == .ready)
    }

    @Test func anOlderEngineIsUpdated() {
        #expect(EngineAssessment.assess(.success(status("2026.12.4")), bundledVersion: "2026.12.5") == .install(.older))
    }

    @Test func aFailingOrUnknownStatusIsALegacyInstall() {
        #expect(EngineAssessment.assess(.failure(EngineError.failed(code: "other", message: "usage")), bundledVersion: "1.0.0") == .install(.legacy))
        #expect(EngineAssessment.assess(.failure(EngineError.badOutput("x")), bundledVersion: "1.0.0") == .install(.legacy))
        #expect(EngineAssessment.assess(.success(status(nil)), bundledVersion: "1.0.0") == .install(.legacy))
        #expect(EngineAssessment.assess(.success(status("", tag: nil)), bundledVersion: "1.0.0") == .install(.legacy))
        #expect(EngineAssessment.assess(.success(status(nil, tag: "v1.0.0")), bundledVersion: "1.0.0") == .ready)
    }

    @Test func busyAndTimeoutsAreNotMistakenForALegacyEngine() {
        #expect(EngineAssessment.assess(.failure(EngineError.failed(code: "busy", message: "")), bundledVersion: "1.0.0") == .unreadable)
        #expect(EngineAssessment.assess(.failure(EngineError.timedOut), bundledVersion: "1.0.0") == .unreadable)
    }
}

@Suite struct ProjectsScopeTests {
    private func list(project: Bool, _ entries: [(ListSection, String)]) -> ListResult {
        ListResult(ok: true, path: "/l", project: project,
                   entries: entries.map { ListEntry(section: $0.0, text: $0.1, path: $0.1, exists: true) }, overrides: [])
    }

    @Test func scopeComesFromTheProjectFlagAndTheFolderUnderAllow() {
        let folder = "/Users/me/Developer"
        #expect(ProjectsFolder.scope(of: list(project: false, [(.allow, folder)]), folder: folder) == .everything)
        #expect(ProjectsFolder.scope(of: list(project: true, [(.allow, folder)]), folder: folder) == .everything)
        #expect(ProjectsFolder.scope(of: list(project: true, []), folder: folder) == .onlyOpened)
        #expect(ProjectsFolder.scope(of: list(project: false, []), folder: folder) == .neither)
        // Under another section the folder is not allowed.
        #expect(ProjectsFolder.scope(of: list(project: true, [(.readonly, folder)]), folder: folder) == .onlyOpened)
        #expect(ProjectsFolder.scope(of: list(project: true, []), folder: nil) == .onlyOpened)
    }

    @Test func aTrailingSlashStillMatches() {
        #expect(ProjectsFolder.isAllowed("/Users/me/Developer/", in: list(project: false, [(.allow, "/Users/me/Developer")])))
    }

    @Test func theFolderIsRememberedOrRecoveredFromTheOnlyAllowEntry() {
        let one = list(project: false, [(.allow, "/Users/me/Developer"), (.deny, "/Users/me/.ssh")])
        #expect(ProjectsFolder.recover(remembered: "/x", list: one) == "/x")
        #expect(ProjectsFolder.recover(remembered: nil, list: one) == "/Users/me/Developer")
        #expect(ProjectsFolder.recover(remembered: "", list: one) == "/Users/me/Developer")
        let two = list(project: false, [(.allow, "/a"), (.allow, "/b")])
        #expect(ProjectsFolder.recover(remembered: nil, list: two) == nil)
    }

    @Test func narrowingRemovesTheFolderThenTurnsProjectOn() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list_remove_/Users/me/Developer", #"{"ok":true,"changed":true}"#)
        try fake.respond("list_project_on", #"{"ok":true,"changed":true,"project":true}"#)
        try await EngineClient(paths: fake.paths).applyProjectsScope(.onlyOpened, folder: "/Users/me/Developer", folderAllowed: true)
        #expect(fake.calls == ["list remove /Users/me/Developer", "list project on"])
    }

    @Test func narrowingSkipsTheRemoveWhenTheFolderIsNotAllowed() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list_project_on", #"{"ok":true}"#)
        try await EngineClient(paths: fake.paths).applyProjectsScope(.onlyOpened, folder: "/Users/me/Developer", folderAllowed: false)
        #expect(fake.calls == ["list project on"])
    }

    @Test func wideningAddsTheFolderThenTurnsProjectOff() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list_add_allow_/Users/me/Developer", #"{"ok":true,"changed":true}"#)
        try fake.respond("list_project_off", #"{"ok":true,"changed":true,"project":false}"#)
        try await EngineClient(paths: fake.paths).applyProjectsScope(.everything, folder: "/Users/me/Developer", folderAllowed: false)
        #expect(fake.calls == ["list add allow /Users/me/Developer", "list project off"])
    }
}

@Suite struct StreamingProcessTests {
    private func zsh(_ script: String) -> (URL, [String]) { (URL(fileURLWithPath: "/bin/zsh"), ["-f", "-c", script]) }

    @Test func stopEndsACooperativeChildQuickly() async throws {
        let (exe, args) = zsh("sleep 30")
        let child = StreamingProcess()
        _ = try child.start(exe, args)
        let started = Date()
        #expect(await child.stop(timeout: 15))
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(!child.isRunning)
    }

    @Test func stopKillsAChildThatIgnoresSIGTERMAfterTheTimeout() async throws {
        let (exe, args) = zsh("trap '' TERM; while true; do sleep 1; done")
        let child = StreamingProcess()
        _ = try child.start(exe, args)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await child.stop(timeout: 0.5) == false)
        for _ in 0..<40 where child.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!child.isRunning)
    }

    @Test func aChattyChildCannotGrowTheQueue() async throws {
        let (exe, args) = zsh("for i in {1..5000}; do print $i; done")
        let child = StreamingProcess()
        let events = try child.start(exe, args)
        try await Task.sleep(for: .seconds(2))
        var lines = 0
        var exited = false
        for await event in events {
            switch event {
            case .stdout, .stderr: lines += 1
            case .exited: exited = true
            }
        }
        #expect(exited)
        #expect(lines <= StreamingProcess.queuedLines)
    }
}
