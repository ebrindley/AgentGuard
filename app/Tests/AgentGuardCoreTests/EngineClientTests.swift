import Foundation
import Testing
@testable import AgentGuardCore

/// A disposable home with a fake `agent-guard` that answers from files
/// (Fixtures/fake-agent-guard.zsh).
struct FakeEngine {
    let home: URL
    var paths: AppPaths { AppPaths(home: home) }
    var bin: URL { paths.cli.deletingLastPathComponent() }

    init(installed: Bool = true) throws {
        home = FileManager.default.temporaryDirectory.appending(path: "ag-fake-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        guard installed else { return }
        try FileManager.default.createDirectory(at: bin.appending(path: "responses"), withIntermediateDirectories: true)
        let script = Bundle.module.url(forResource: "fake-agent-guard", withExtension: "zsh", subdirectory: "Fixtures")!
        try FileManager.default.copyItem(at: script, to: paths.cli)
    }

    func respond(_ key: String, _ json: String, exit code: Int = 0) throws {
        let base = bin.appending(path: "responses/\(key.replacingOccurrences(of: "/", with: "%"))")
        try json.write(to: base.appendingPathExtension("json"), atomically: true, encoding: .utf8)
        try String(code).write(to: base.appendingPathExtension("exit"), atomically: true, encoding: .utf8)
    }

    var calls: [String] {
        ((try? String(contentsOf: bin.appending(path: "calls.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }
}

@Suite struct EngineClientTests {
    @Test func listUsesTheJSONFlagAndDecodes() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list", #"{"ok":true,"path":"/p","project":false,"entries":[{"section":"allow","text":"~/a","path":"/a","exists":true,"issue":null}],"overrides":[]}"#)
        let list = try await EngineClient(paths: fake.paths).list()
        #expect(list.entries.map(\.path) == ["/a"])
        #expect(fake.calls == ["list"])
    }

    @Test func rowEditsPreserveOtherRulesAndUnresolvedSpellings() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        let client = EngineClient(paths: fake.paths)
        let allow = ListEntry(section: .allow, text: "~/private", path: "/home/private", exists: true)
        let deny = ListEntry(section: .deny, text: "~/private", path: allow.path, exists: true)
        let linked = ListEntry(section: .deny, text: "\"~/link/../private\"", path: allow.path, exists: true)
        for rows in [[allow, deny], [linked, deny], [linked], [deny]] {
            let list = ListResult(ok: true, path: "/list", project: false, entries: rows, overrides: [])
            try fake.respond("list", String(decoding: JSONEncoder().encode(list), as: UTF8.self))
            let selected = rows == [deny] ? allow : rows[0]
            await #expect(throws: EngineError.self) { try await client.edit(selected, movingTo: nil) }
            await #expect(throws: EngineError.self) { try await client.edit(selected, movingTo: .readonly) }
        }
        #expect(fake.calls == Array(repeating: "list", count: 8))
        try fake.respond("list_remove_/home/private", #"{"ok":true,"changed":true}"#)
        try await client.edit(deny, movingTo: nil)
        #expect(fake.calls.last == "list remove /home/private")
    }

    @Test func mutatingCommandsPassTheirArguments() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        let client = EngineClient(paths: fake.paths)
        try fake.respond("list_add_readonly_/Users/me/x", #"{"ok":true,"changed":true,"entry":{"section":"readonly","text":"~/x","path":"/Users/me/x","exists":true,"issue":null}}"#)
        let change = try await client.add(.readonly, path: "/Users/me/x")
        #expect(change.changed == true && change.entry?.section == .readonly)
        try fake.respond("list_remove_/Users/me/x", #"{"ok":true,"changed":true}"#)
        #expect(try await client.remove(path: "/Users/me/x").changed == true)
        try fake.respond("list_project_on", #"{"ok":true}"#)
        try fake.respond("list_project_off", #"{"ok":true}"#)
        _ = try await client.setProject(true)
        _ = try await client.setProject(false)
        try fake.respond("cloud-login_aws_on", #"{"ok":true,"aws":"on","gcloud":"off","azure":"off"}"#)
        #expect(try await client.setCloudLogin(.aws, on: true).aws == "on")
        #expect(fake.calls == ["list add readonly /Users/me/x", "list remove /Users/me/x", "list project on",
                               "list project off", "cloud-login aws on"])
    }

    @Test func statusUpdateCheckAndDoctor() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        let client = EngineClient(paths: fake.paths)
        try fake.respond("status", #"{"ok":true,"version":"1.2.3","tag":"v1.2.3"}"#)
        #expect(try await client.status().tag == "v1.2.3")
        try fake.respond("update_--check", #"{"ok":true,"status":"current","installed":"v1.2.3","latest":"v1.2.3"}"#)
        #expect(try await client.updateCheck().status == .current)
        // doctor exits 1 when a check fails, but still prints its report.
        try fake.respond("doctor", #"{"ok":false,"checks":[{"harness":"opencode","result":"FAIL","check":"x"}]}"#, exit: 1)
        let report = try await client.doctor()
        #expect(!report.ok && report.checks.count == 1)
    }

    @Test func updateCheckSwitchIsNotJSON() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        let client = EngineClient(paths: fake.paths)
        try fake.respond("update-check_on", "Update check is on.")
        try await client.setUpdateCheck(true)
        #expect(fake.calls == ["update-check on"])
        await #expect(throws: EngineError.failed(code: "other", message: "no response for update-check_off")) {
            try await client.setUpdateCheck(false)
        }
    }

    @Test func busyAnswersAreRetried() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list_project_on", #"{"ok":false,"error":"Another Agent Guard operation is running.","code":"busy"}"#, exit: 1)
        let client = EngineClient(paths: fake.paths)
        await #expect(throws: EngineError.failed(code: "busy", message: "Another Agent Guard operation is running.")) {
            try await client.setProject(true)
        }
        // One attempt plus four retries.
        #expect(fake.calls.count == 5)
    }

    @Test func failureEnvelopeBecomesAnErrorWithItsCode() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("list_add_allow_/etc", #"{"ok":false,"error":"/etc is too sensitive to allow.","code":"refused-sensitive"}"#, exit: 1)
        await #expect(throws: EngineError.failed(code: "refused-sensitive", message: "/etc is too sensitive to allow.")) {
            try await EngineClient(paths: fake.paths).add(.allow, path: "/etc")
        }
    }

    @Test func nonZeroExitWithoutJSONUsesTheLastStderrLine() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        // The fake exits 2 with "no response for status" on stderr.
        await #expect(throws: EngineError.failed(code: "other", message: "no response for status")) {
            try await EngineClient(paths: fake.paths).status()
        }
    }

    @Test func garbageOutputIsReportedAsBadOutput() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        try fake.respond("status", "<html>")
        do {
            _ = try await EngineClient(paths: fake.paths).status()
            Issue.record("expected an error")
        } catch let error as EngineError {
            guard case .badOutput = error else { Issue.record("wrong error \(error)"); return }
        }
    }

    @Test func missingEngineIsNotInstalled() async throws {
        let fake = try FakeEngine(installed: false)
        defer { fake.remove() }
        #expect(!fake.paths.engineInstalled)
        await #expect(throws: EngineError.notInstalled) { try await EngineClient(paths: fake.paths).status() }
    }

    @Test func slowEngineTimesOut() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        let start = Date()
        await #expect(throws: EngineError.timedOut) {
            _ = try await EngineClient.runScript(fake.paths.cli, ["sleep"], timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func bundledDetectorRunsWithoutAnInstalledEngine() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        // The detector is the same kind of script, run as `zsh -f script --json`.
        try fake.respond("default", #"{"ok":true,"projects":[{"path":"/Users/me/Developer","repos":2}],"suggested":"/Users/me/Developer","credentials":[],"cloud":[]}"#)
        let detect = try await EngineClient.detect(script: fake.paths.cli)
        #expect(detect.suggested == "/Users/me/Developer" && detect.projects.first?.repos == 2)
    }

    @Test func launcherArgumentsAndEnvironment() {
        #expect(EngineClient.launcherArguments(projects: ["/a b", "/c"]) == ["--project", "/a b", "--project", "/c"])
        #expect(EngineClient.launcherArguments(projects: []).isEmpty)
        #expect(EngineClient.launcherEnvironment(autoUpdate: true) == ["AGENT_GUARD_APP": "1", "AGENT_GUARD_APP_AUTO_UPDATE": "1"])
        #expect(EngineClient.launcherEnvironment(autoUpdate: false) == ["AGENT_GUARD_APP": "1"])
    }

    @Test func bundledEngineLocatesItsFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ag-bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(BundledEngine.locate(in: dir) == nil)
        for name in ["install.sh", "agent-guard-2026.12.5.tar.gz", "agent-guard-2026.12.5.tar.gz.sha256", "detect.zsh"] {
            try "x".write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
        }
        let bundled = try #require(BundledEngine.locate(in: dir))
        #expect(bundled.version == "2026.12.5" && bundled.detectScript != nil)
        #expect(bundled.installArguments(projects: "/Users/me/Developer")
            == ["-f", dir.appending(path: "install.sh").path, "--archive", dir.appending(path: "agent-guard-2026.12.5.tar.gz").path,
                "--gui", "--native-app", "--projects", "/Users/me/Developer"])
        #expect(!bundled.installArguments().contains("--projects"))
    }

    @Test func streamingProcessReportsAMissingExecutable() {
        #expect(throws: (any Error).self) {
            _ = try StreamingProcess().start(URL(fileURLWithPath: "/nonexistent/launcher"))
        }
    }

    @Test func streamingProcessDeliversLinesAndExit() async throws {
        let fake = try FakeEngine()
        defer { fake.remove() }
        let script = fake.bin.appending(path: "stream.zsh")
        try "print agent-guard-stage: one\nprint -u2 agent-guard-error: other: boom\nexit 3\n".write(to: script, atomically: true, encoding: .utf8)
        let process = StreamingProcess()
        var events: [ProcessEvent] = []
        for await event in try process.start(URL(fileURLWithPath: "/bin/zsh"), ["-f", script.path]) { events.append(event) }
        #expect(events.contains(.stdout("agent-guard-stage: one")))
        #expect(events.contains(.stderr("agent-guard-error: other: boom")))
        #expect(events.last == .exited(3))
    }
}
