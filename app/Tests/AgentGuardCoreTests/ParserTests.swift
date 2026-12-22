import Foundation
import Testing
@testable import AgentGuardCore

@Suite struct StageParserTests {
    @Test func stageLines() {
        #expect(StageParser.parse("agent-guard-stage: opencode-found") == .stage("opencode-found"))
        #expect(StageParser.parse("agent-guard-stage:opening\r") == .stage("opening"))
        #expect(StageParser.parse("agent-guard-stage:") == .other("agent-guard-stage:"))
    }

    @Test func errorLinesWithKnownCodes() {
        #expect(StageParser.parse("agent-guard-error: opencode-running: OpenCode is already open.")
            == .error(code: .openCodeRunning, message: "OpenCode is already open."))
        #expect(StageParser.parse("agent-guard-error: opencode-missing: OpenCode.app not found")
            == .error(code: .openCodeMissing, message: "OpenCode.app not found"))
        #expect(StageParser.parse("agent-guard-error: update-failed: Update failed: run agent-guard update.")
            == .error(code: .updateFailed, message: "Update failed: run agent-guard update."))
        #expect(StageParser.parse("agent-guard-error: project-off: @project is off")
            == .error(code: .projectOff, message: "@project is off"))
        #expect(StageParser.parse("agent-guard-error: other: something broke")
            == .error(code: .other, message: "something broke"))
    }

    @Test func errorLinesWithoutAKnownCode() {
        #expect(StageParser.parse("agent-guard-error: cannot read the list: nothing here")
            == .error(code: .other, message: "cannot read the list: nothing here"))
        #expect(StageParser.parse("agent-guard-error: plain message")
            == .error(code: .other, message: "plain message"))
        #expect(StageParser.parse("agent-guard-error: opencode-running")
            == .error(code: .other, message: "opencode-running"))
    }

    @Test func otherLines() {
        #expect(StageParser.parse("  hello ") == .other("hello"))
        #expect(StageParser.parse("") == .other(""))
        // A stage prefix in the middle of a line is not a stage line.
        #expect(StageParser.parse("log agent-guard-stage: opening") == .other("log agent-guard-stage: opening"))
    }

    @Test func labels() {
        #expect(StageParser.label(forStage: "opening") == "Opening OpenCode")
        #expect(StageParser.label(forStage: "opencode-update-skipped") == "Skipped the OpenCode update")
        #expect(StageParser.label(forStage: "selftest") == "Confirming configuration")
        #expect(StageParser.label(forStage: "install-files") == "Install files")
        #expect(StageParser.label(forStage: "assemble") == "Installing Agent Guard")
        #expect(StageParser.label(forStage: "assemble", update: true) == "Installing the Agent Guard update")
    }

    @Test func progressTextCountsTheInstallerStages() {
        #expect(StageParser.progressText(forStage: "prepare", update: true) == "Getting ready (1 of 6)")
        #expect(StageParser.progressText(forStage: "assemble", update: true) == "Installing the Agent Guard update (2 of 6)")
        #expect(StageParser.progressText(forStage: "finish", update: true) == "Finishing up (6 of 6)")
        #expect(StageParser.progressText(forStage: "install-files", update: true) == "Install files")
    }

    @Test func progressFollowsTheInstallerStages() {
        var p = StageProgress()
        var previous = p.fraction
        #expect(previous == 0)
        for stage in StageParser.installerStages {
            p.advance(to: stage)
            #expect(p.fraction > previous && p.fraction < 1)
            previous = p.fraction
        }
        p.finish()
        #expect(p.fraction == 1)
    }

    @Test func unknownStagesMoveTheBarLittleAndNeverToTheEnd() {
        var p = StageProgress()
        for i in 0..<50 { p.advance(to: "new-stage-\(i)") }
        #expect(p.fraction > 0 && p.fraction <= 0.95)
        p.advance(to: "assemble")
        p.advance(to: "prepare")
        #expect(p.fraction < 1)
    }

    @Test func lineBufferSplitsAcrossChunks() {
        var b = LineBuffer()
        #expect(b.append(Data("agent-guard-st".utf8)).isEmpty)
        #expect(b.append(Data("age: opening\nsecond\nthi".utf8)) == ["agent-guard-stage: opening", "second"])
        #expect(b.flush() == "thi")
        #expect(b.flush() == nil)
    }

    @Test func lineBufferCutsLongLines() {
        var b = LineBuffer(maxLine: 8)
        let lines = b.append(Data((String(repeating: "x", count: 100) + "\nok\n").utf8))
        #expect(lines == ["xxxxxxxx", "ok"])
    }
}

@Suite struct VersionTests {
    @Test func comparison() {
        #expect(AGVersion.isOlder("2026.12.4", than: "2026.12.5"))
        #expect(!AGVersion.isOlder("2026.12.5", than: "2026.12.5"))
        #expect(AGVersion.isOlder("v2026.12.5", than: "2026.12.5.1"))
        #expect(!AGVersion.isOlder("2026.12.5.1", than: "2026.12.5"))
        #expect(AGVersion.isOlder("2026.9.30", than: "2026.10.1"))
        #expect(!AGVersion.isOlder("0.0.0", than: "0.0.0"))
        #expect(AGVersion.isOlder("0.0.0", than: "0.0.1"))
        #expect(!AGVersion.isOlder("1.2", than: "1.2.0"))
    }

    @Test func nonNumericVersionsCompareAsNeither() {
        #expect(!AGVersion.isOlder("dev", than: "1.0.0"))
        #expect(!AGVersion.isOlder("1.0.0", than: "1.0.0-rc1"))
        #expect(!AGVersion.isOlder("", than: "1.0.0"))
        #expect(!AGVersion.isOlder("1..0", than: "1.0.1"))
        #expect(!AGVersion.isValid("v"))
    }

    @Test func tagFromRedirect() {
        let repo = ReleaseSource.repo
        #expect(AGVersion.tag(fromRedirect: "\(repo)/releases/tag/v2026.12.5") == "v2026.12.5")
        #expect(AGVersion.tag(fromRedirect: "\(repo)/releases/tag/v2026.12.5.1") == "v2026.12.5.1")
        #expect(AGVersion.tag(fromRedirect: "\(repo)/releases/tag/2026.12.5") == nil)
        #expect(AGVersion.tag(fromRedirect: "\(repo)/releases/tag/v1.0-rc1") == nil)
        #expect(AGVersion.tag(fromRedirect: "https://evil.example/releases/tag/v1.0.0") == nil)
        #expect(AGVersion.tag(fromRedirect: "\(repo)/releases") == nil)
    }
}

@Suite struct PathDisplayTests {
    @Test func abbreviation() {
        #expect(PathDisplay.abbreviated("/Users/me/Developer/x", home: "/Users/me") == "~/Developer/x")
        #expect(PathDisplay.abbreviated("/Users/me", home: "/Users/me") == "~")
        #expect(PathDisplay.abbreviated("/Users/me/x", home: "/Users/me/") == "~/x")
        #expect(PathDisplay.abbreviated("/Users/meagain/x", home: "/Users/me") == "/Users/meagain/x")
        #expect(PathDisplay.abbreviated("/opt/x", home: "/Users/me") == "/opt/x")
        #expect(PathDisplay.abbreviated("/opt/x", home: "/") == "/opt/x")
    }

    @Test func nameAndParent() {
        #expect(PathDisplay.name("/Users/me/Developer/x") == "x")
        #expect(PathDisplay.name("/") == "/")
        #expect(PathDisplay.parent("/Users/me/Developer/x", home: "/Users/me") == "~/Developer")
        #expect(PathDisplay.parent("/Users/me/x", home: "/Users/me") == "~")
    }
}
