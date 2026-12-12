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

    private func proc(_ pid: Int32, started: Date? = nil) -> OpenCodeProcess { OpenCodeProcess(pid: pid, started: started) }

    @Test func aPIDThatWasAlreadyRunningIsNotOurs() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: [100, 200])
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: true, current: [proc(100), proc(200)]) == .waiting)
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: true, current: []) == .waiting)
    }

    @Test func aNewPIDMeansOpen() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: [100])
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: true, current: [proc(100), proc(4321)]) == .open)
        #expect(d.newProcesses(in: [proc(100), proc(4321)]) == [proc(4321)])
    }

    @Test func aReusedPIDThatStartedAfterTheLaunchCounts() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, launchedAt: t0, snapshot: [100])
        #expect(d.isNew(proc(100, started: t0.addingTimeInterval(3))))
        #expect(!d.isNew(proc(100, started: t0.addingTimeInterval(-3600))))
    }

    @Test func withoutASnapshotTheStartTimeDecides() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, launchedAt: t0, snapshot: nil)
        #expect(d.isNew(proc(7, started: t0.addingTimeInterval(2))))
        #expect(!d.isNew(proc(7, started: t0.addingTimeInterval(-60))))
        #expect(!d.isNew(proc(7, started: nil)))
    }

    @Test func desktopNeverBecomesOpenOnATimeout() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: [100])
        let old = [proc(100)]
        #expect(d.verdict(now: t0.addingTimeInterval(59), launcherRunning: true, current: old) == .waiting)
        #expect(d.verdict(now: t0.addingTimeInterval(60), launcherRunning: true, current: old) == .stillStarting)
        #expect(d.verdict(now: t0.addingTimeInterval(600), launcherRunning: true, current: old) == .stillStarting)
        // It can still open later.
        #expect(d.verdict(now: t0.addingTimeInterval(600), launcherRunning: true, current: old + [proc(555)]) == .open)
    }

    @Test func cliIsOpenWhenTheLauncherKeepsRunningAfterOpening() {
        let d = OpenDetector(mode: .cli, openingAt: t0, snapshot: [])
        #expect(d.verdict(now: t0.addingTimeInterval(1), launcherRunning: true, current: []) == .waiting)
        #expect(d.verdict(now: t0.addingTimeInterval(2), launcherRunning: true, current: []) == .open)
        #expect(d.verdict(now: t0.addingTimeInterval(5), launcherRunning: false, current: []) == .waiting)
    }

    @Test func onlyNewProcessesDescendedFromOurLauncherAreOurs() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: [100])
        // 100 was open before. 200 descends from our launcher (pid 50). 300 is new but
        // has another parent: the user opened it from the Dock. A shared session proves nothing.
        let ours = d.ours(in: [proc(100), proc(200), proc(300)], launcher: 50, descends: { pid, ancestor in
            ancestor == 50 && (pid == 200 || pid == 100)
        })
        #expect(ours.map(\.pid) == [200])
    }

    @Test func aProcessSeenToDescendIsStillOursAfterTheLauncherExits() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: [100])
        let seen = proc(200, started: t0.addingTimeInterval(4))
        let none: (Int32, Int32) -> Bool = { _, _ in false }
        #expect(d.ours(in: [seen], launcher: nil, owned: [seen], descends: none) == [seen])
        // A different process that reuses the PID is not the one that was seen.
        let reused = proc(200, started: t0.addingTimeInterval(900))
        #expect(d.ours(in: [reused], launcher: nil, owned: [seen], descends: none).isEmpty)
        #expect(d.ours(in: [proc(300)], launcher: nil, owned: [seen], descends: none).isEmpty)
    }

    @Test func aPreexistingOpenCodeIsNeverOurs() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: [100])
        let old = proc(100)
        let ours = d.ours(in: [old], launcher: 50, owned: [old], descends: { _, _ in true })
        #expect(ours.isEmpty)
    }

    @Test func withoutASnapshotNothingIsOurs() {
        let d = OpenDetector(mode: .desktopApp, openingAt: t0, snapshot: nil)
        let ours = d.ours(in: [proc(1, started: t0)], launcher: 50, descends: { _, _ in true })
        #expect(ours.isEmpty)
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

@Suite struct ProcessQueryTests {
    @Test func readsThisProcess() {
        let me = getpid()
        let started = ProcessQuery.startTime(of: me)
        #expect(started != nil)
        #expect(started.map { $0 <= Date() && Date().timeIntervalSince($0) < 86_400 * 30 } == true)
        #expect(ProcessQuery.parent(of: me) == getppid())
        #expect(ProcessQuery.session(of: me) == getsid(0))
        #expect(ProcessQuery.startTime(of: 2_000_000_000) == nil)
    }

    @Test func descendsFollowsTheParentChain() async throws {
        let child = StreamingProcess()
        _ = try child.start(URL(fileURLWithPath: "/bin/zsh"), ["-f", "-c", "sleep 5"])
        defer { child.terminate() }
        #expect(ProcessQuery.descends(child.processIdentifier, from: getpid()))
        #expect(!ProcessQuery.descends(getpid(), from: child.processIdentifier))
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

    let dev = "/Users/me/Developer"

    @Test func scopeComesFromTheProjectFlagAndTheFolderUnderAllow() {
        #expect(ProjectsFolder.scope(of: list(project: false, [(.allow, dev)]), folder: dev) == .everything)
        #expect(ProjectsFolder.scope(of: list(project: true, [(.allow, dev)]), folder: dev) == .everything)
        #expect(ProjectsFolder.scope(of: list(project: true, []), folder: dev) == .onlyOpened)
        #expect(ProjectsFolder.scope(of: list(project: false, []), folder: dev) == .neither)
        #expect(ProjectsFolder.scope(of: list(project: true, [(.readonly, dev)]), folder: dev) == .onlyOpened)
        #expect(ProjectsFolder.scope(of: list(project: true, []), folder: nil) == .onlyOpened)
    }

    @Test func aTrailingSlashStillMatches() {
        #expect(ProjectsFolder.isAllowed("/Users/me/Developer/", in: list(project: false, [(.allow, dev)])))
    }

    @Test func narrowingRemovesTheGrantForASymlinkedSetupFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let real = root.appending(path: "Work")
        let link = root.appending(path: "Projects")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let installed = list(project: false, [(.allow, real.path)])
        let folder = ProjectsFolder.setupPath(link.path)
        #expect(ProjectsFolder.scope(of: installed, folder: folder) == .everything)
        #expect(ProjectsFolder.planScope(.onlyOpened, folder: folder, list: installed).steps == [.remove(real.path), .project(true)])
    }

    @Test func theFolderIsRememberedOrRecoveredFromTheOnlyAllowEntry() {
        let one = list(project: false, [(.allow, dev), (.deny, "/Users/me/.ssh")])
        #expect(ProjectsFolder.recover(remembered: "/x", list: one) == "/x")
        #expect(ProjectsFolder.recover(remembered: nil, list: one) == dev)
        #expect(ProjectsFolder.recover(remembered: "", list: one) == dev)
        let two = list(project: false, [(.allow, "/a"), (.allow, "/b")])
        #expect(ProjectsFolder.recover(remembered: nil, list: two) == nil)
    }

    // Narrowing: `list remove` clears a path from every section, so it runs only on a folder under ALLOW alone.

    @Test func narrowingRemovesTheFolderThenTurnsProjectOn() {
        let plan = ProjectsFolder.planScope(.onlyOpened, folder: dev, list: list(project: false, [(.allow, dev)]))
        #expect(plan.steps == [.remove(dev), .project(true)])
        #expect(plan.notes.isEmpty)
    }

    @Test func narrowingNeverRemovesAFolderAlsoListedElsewhere() {
        for other in [ListSection.deny, .readonly] {
            let plan = ProjectsFolder.planScope(.onlyOpened, folder: dev, list: list(project: false, [(.allow, dev), (other, dev)]))
            #expect(plan.steps == [.project(true)])
            #expect(plan.notes.count == 1 && plan.notes[0].contains("still allowed"))
        }
    }

    @Test func narrowingLeavesADenyOrReadOnlyEntryAlone() {
        for other in [ListSection.deny, .readonly] {
            let plan = ProjectsFolder.planScope(.onlyOpened, folder: dev, list: list(project: false, [(other, dev)]))
            #expect(plan.steps == [.project(true)])
        }
    }

    @Test func narrowingWithAnUnknownFolderStillTurnsProjectOnAndAsksForIt() {
        let plan = ProjectsFolder.planScope(.onlyOpened, folder: nil, list: list(project: false, []))
        #expect(plan.steps == [.project(true)])
        #expect(plan.notes.count == 1 && plan.notes[0].contains("Choose your projects folder"))
    }

    @Test func wideningAddsTheFolderThenTurnsProjectOff() {
        let plan = ProjectsFolder.planScope(.everything, folder: dev, list: list(project: true, []))
        #expect(plan.steps == [.add(dev), .project(false)])
        let already = ProjectsFolder.planScope(.everything, folder: dev, list: list(project: true, [(.allow, dev)]))
        #expect(already.steps == [.project(false)])
    }

    @Test func wideningNeverMovesAFolderOutOfDenyOrReadOnly() {
        for other in [ListSection.deny, .readonly] {
            let plan = ProjectsFolder.planScope(.everything, folder: dev, list: list(project: true, [(other, dev)]))
            #expect(plan.steps.isEmpty)
            #expect(plan.notes.count == 1)
            #expect(plan.refused)
        }
    }

    // Changing the folder moves the grant.

    @Test func inEverythingModeTheGrantMovesToTheNewFolder() {
        let plan = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: false, [(.allow, "/old")]))
        #expect(plan.steps == [.add("/new"), .remove("/old")])
    }

    @Test func aRefusedNewFolderKeepsTheOldGrantAndIsMarkedRefused() {
        for other in [ListSection.deny, .readonly] {
            let plan = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: false, [(.allow, "/old"), (other, "/new")]))
            #expect(plan.refused)
            #expect(plan.steps.isEmpty)
            #expect(plan.notes.count == 1 && plan.notes[0].contains("did not allow"))
        }
        let fine = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: false, [(.allow, "/old")]))
        #expect(!fine.refused)
    }

    @Test func theEngineLeavesTheOldGrantWhenTheMoveIsRefused() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list", #"{"ok":true,"path":"/p","project":false,"entries":[{"section":"allow","text":"/old","path":"/old","exists":true,"issue":null},{"section":"deny","text":"/new","path":"/new","exists":true,"issue":null}],"overrides":[]}"#)
        let outcome = try await EngineClient(paths: fake.paths).moveProjectsFolder(from: "/old", to: "/new")
        #expect(outcome.refused)
        #expect(fake.calls == ["list"])
    }

    @Test func inEverythingModeAnOldFolderAlsoListedElsewhereIsKept() {
        let plan = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: false, [(.allow, "/old"), (.deny, "/old")]))
        #expect(plan.steps == [.add("/new")])
        #expect(plan.notes.count == 1)
    }

    @Test func inNarrowModeNeitherFolderStaysUnderAllow() {
        let plan = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: true, [(.allow, "/new")]))
        #expect(plan.steps == [.remove("/new")])
        let both = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: true, [(.allow, "/old"), (.allow, "/new")]))
        // With the old folder allowed the list is in Everything mode, so the grant moves.
        #expect(both.steps == [.remove("/old")])
        // Another section's entry for the new folder is never removed.
        let mixed = ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: true, [(.allow, "/new"), (.deny, "/new")]))
        #expect(mixed.steps.isEmpty && mixed.notes.count == 1)
    }

    @Test func movingToTheSameFolderOrWithNeitherModeDoesNothing() {
        #expect(ProjectsFolder.planMove(from: dev, to: dev + "/", list: list(project: false, [(.allow, dev)])).steps.isEmpty)
        #expect(ProjectsFolder.planMove(from: "/old", to: "/new", list: list(project: false, [])).steps.isEmpty)
    }

    @Test func theEngineIsAskedForTheListFirstAndRunsThePlan() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list", #"{"ok":true,"path":"/p","project":false,"entries":[{"section":"allow","text":"/Users/me/Developer","path":"/Users/me/Developer","exists":true,"issue":null}],"overrides":[]}"#)
        try fake.respond("list_remove_/Users/me/Developer", #"{"ok":true,"changed":true}"#)
        try fake.respond("list_project_on", #"{"ok":true,"changed":true,"project":true}"#)
        let outcome = try await EngineClient(paths: fake.paths).applyProjectsScope(.onlyOpened, folder: dev)
        #expect(outcome.notes.isEmpty && !outcome.refused)
        #expect(fake.calls == ["list", "list remove /Users/me/Developer", "list project on"])
    }

    @Test func aFolderUnderDenyIsNotRemovedByTheEngineCall() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list", #"{"ok":true,"path":"/p","project":false,"entries":[{"section":"allow","text":"/Users/me/Developer","path":"/Users/me/Developer","exists":true,"issue":null},{"section":"deny","text":"/Users/me/Developer","path":"/Users/me/Developer","exists":true,"issue":null}],"overrides":[]}"#)
        try fake.respond("list_project_on", #"{"ok":true}"#)
        let outcome = try await EngineClient(paths: fake.paths).applyProjectsScope(.onlyOpened, folder: dev)
        #expect(outcome.notes.count == 1)
        #expect(fake.calls == ["list", "list project on"])
    }

    @Test func movingTheFolderAddsThenRemoves() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list", #"{"ok":true,"path":"/p","project":false,"entries":[{"section":"allow","text":"/old","path":"/old","exists":true,"issue":null}],"overrides":[]}"#)
        try fake.respond("list_add_allow_/new", #"{"ok":true,"changed":true}"#)
        try fake.respond("list_remove_/old", #"{"ok":true,"changed":true}"#)
        _ = try await EngineClient(paths: fake.paths).moveProjectsFolder(from: "/old", to: "/new")
        #expect(fake.calls == ["list", "list add allow /new", "list remove /old"])
    }
}

@Suite struct EventQueueTests {
    private func drain(_ queue: EventQueue) async -> [ProcessEvent] {
        queue.finish()
        var events: [ProcessEvent] = []
        while let event = await queue.next() { events.append(event) }
        return events
    }

    @Test func protocolLinesHaveAHardCeilingButTheLatestErrorAndOpeningSurvive() async {
        let queue = EventQueue(plainLimit: 500, protocolLimit: 1000)
        queue.push(.stdout("agent-guard-stage: opening"))
        queue.push(.stdout("agent-guard-error: update-failed: first"))
        for i in 0..<5000 { queue.push(.stdout("agent-guard-stage: s\(i)")) }
        queue.push(.stderr("agent-guard-error: other: latest"))
        for i in 0..<3000 { queue.push(.stdout("agent-guard-stage: t\(i)")) }
        #expect(queue.counts.protocolLines == 1000)
        queue.push(.exited(0))
        let events = await drain(queue)
        let lines = events.compactMap { event -> String? in
            switch event { case .stdout(let l), .stderr(let l): return l; case .exited: return nil }
        }
        #expect(lines.count == 1000)
        #expect(lines.contains("agent-guard-stage: opening"))
        #expect(lines.contains("agent-guard-error: other: latest"))
        // The oldest stage lines went first; the newest are all there, in order.
        #expect(lines.last == "agent-guard-stage: t2999")
        #expect(!lines.contains("agent-guard-stage: s0"))
        #expect(events.last == .exited(0))
    }

    @Test func plainLinesAreDroppedOnArrivalPastTheirLimit() async {
        let queue = EventQueue(plainLimit: 10, protocolLimit: 1000)
        for i in 0..<100 { queue.push(.stdout("plain \(i)")) }
        queue.push(.stdout("agent-guard-stage: x"))
        #expect(queue.counts.plain == 10)
        let events = await drain(queue)
        #expect(events.count == 11)
    }

    @Test func aConsumerThatWaitsIsWokenByAPush() async {
        let queue = EventQueue(plainLimit: 10, protocolLimit: 10)
        let waiting = Task { await queue.next() }
        try? await Task.sleep(for: .milliseconds(100))
        queue.push(.stdout("hello"))
        #expect(await waiting.value == .stdout("hello"))
    }
}

@Suite struct ProcessEnvironmentTests {
    @Test func aCleanEnvironmentInheritsNothing() async throws {
        let result = try await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/env"), environment: ["ONLY": "1"], inheritEnvironment: false)
        #expect(result.stdout == "ONLY=1\n")
    }

    @Test func theArchiveToolsGetNoZipinfoVariables() {
        #expect(SelfUpdate.archiveToolEnvironment["ZIPINFO"] == nil)
        #expect(SelfUpdate.archiveToolEnvironment["ZIPINFOOPT"] == nil)
        #expect(SelfUpdate.archiveToolEnvironment.keys.sorted() == ["LC_ALL", "PATH"])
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

    @Test func protocolLinesSurviveAFloodOfPlainOutput() async throws {
        let script = """
        print 'agent-guard-stage: first'
        for i in {1..4000}; do print plain $i; done
        print 'agent-guard-error: other: in the middle'
        for i in {1..4000}; do print plain $i; done
        print 'agent-guard-stage: last'
        """
        let (exe, args) = zsh(script)
        let child = StreamingProcess()
        let events = try child.start(exe, args)
        try await Task.sleep(for: .seconds(2))
        var protocolLines: [String] = []
        var plain = 0
        for await event in events {
            switch event {
            case .stdout(let line), .stderr(let line):
                if line.hasPrefix("agent-guard-") { protocolLines.append(line) } else { plain += 1 }
            case .exited: break
            }
        }
        #expect(protocolLines == ["agent-guard-stage: first", "agent-guard-error: other: in the middle", "agent-guard-stage: last"])
        #expect(plain <= StreamingProcess.queuedLines)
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
