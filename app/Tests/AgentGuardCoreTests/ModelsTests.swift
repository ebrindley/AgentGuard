import Foundation
import Testing
@testable import AgentGuardCore

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

@Suite struct ModelsTests {
    @Test func listResult() throws {
        let list = try decode(ListResult.self, """
        {"ok":true,"path":"/Users/me/Agent Guard/Guard List.txt","project":true,
         "entries":[
           {"section":"allow","text":"~/Developer","path":"/Users/me/Developer","exists":true,"issue":null},
           {"section":"readonly","text":"\\"~/My Docs\\"","path":"/Users/me/My Docs","exists":false,"issue":"missing"},
           {"section":"deny","text":"~/Library","path":"/Users/me/Library","exists":true,"issue":"refused-essential"},
           {"section":"allow","text":"/etc","path":"/etc","exists":true,"issue":"refused-sensitive"},
           {"section":"allow","text":"rel","path":"rel","exists":false,"issue":"not-absolute"},
           {"section":"deny","text":"/x","path":"/x","exists":false,"issue":"future-thing"},
           {"section":"allow","text":"a\\tb","path":"a\\tb","exists":false,"issue":"has-tab"}],
         "overrides":[{"deny":"/Users/me/Developer/secret","covers":"/Users/me/Developer"}]}
        """)
        #expect(list.project)
        #expect(list.entries.count == 7)
        #expect(list.entries[6].issue == .hasTab)
        #expect(list.entries[0].section == .allow && list.entries[0].issue == nil)
        #expect(list.entries[1].section == .readonly && list.entries[1].issue == .missing && !list.entries[1].exists)
        #expect(list.entries[2].issue == .refusedEssential)
        #expect(list.entries[3].issue == .refusedSensitive)
        #expect(list.entries[4].issue == .notAbsolute)
        #expect(list.entries[5].issue == .other("future-thing"))
        #expect(list.overrides == [ListOverride(deny: "/Users/me/Developer/secret", covers: "/Users/me/Developer")])
        #expect(Set(list.entries.map(\.id)).count == 7)
    }

    @Test func projectToggleAnswer() throws {
        let a = try decode(Acknowledgement.self, #"{"ok":true,"changed":true,"project":false}"#)
        #expect(a.ok && a.changed == true && a.project == false)
    }

    @Test func listResultWithoutOptionalParts() throws {
        let list = try decode(ListResult.self, #"{"ok":true,"path":"/p","project":false,"entries":[]}"#)
        #expect(list.entries.isEmpty && list.overrides.isEmpty && !list.project)
    }

    @Test func listChange() throws {
        let add = try decode(ListChange.self, """
        {"ok":true,"changed":true,"entry":{"section":"deny","text":"~/x","path":"/Users/me/x","exists":true,"issue":null}}
        """)
        #expect(add.changed == true && add.entry?.section == .deny)
        let remove = try decode(ListChange.self, #"{"ok":true,"changed":false}"#)
        #expect(remove.changed == false && remove.entry == nil)
    }

    @Test func status() throws {
        let s = try decode(EngineStatus.self, """
        {"ok":true,"version":"2026.12.5","tag":"v2026.12.5","release":"2026.12.5-20261205T101010Z",
         "harnesses":["opencode","pi"],"updateCheck":"on","guardList":"/Users/me/Agent Guard/Guard List.txt",
         "nativeApp":true,
         "opencode":{"cli":null,"cliVersion":null,"app":"/Applications/OpenCode.app","appVersion":"2.2.5","appRunning":false},
         "cloudLogins":{"aws":"on","gcloud":"off","azure":"off"}}
        """)
        #expect(s.tag == "v2026.12.5" && s.nativeApp == true)
        #expect(s.opencode?.cli == nil && s.opencode?.app == "/Applications/OpenCode.app" && s.opencode?.appRunning == false)
        #expect(s.cloudLogins?["aws"] == "on")
    }

    @Test func statusOfACheckoutInstallHasNoTag() throws {
        let s = try decode(EngineStatus.self, #"{"ok":true,"version":"dev","tag":null,"release":"dev-fixture"}"#)
        #expect(s.tag == nil && s.opencode == nil)
    }

    @Test func updateCheck() throws {
        let a = try decode(UpdateCheck.self, #"{"ok":true,"status":"available","installed":"v1.0.0","latest":"v1.1.0"}"#)
        #expect(a.status == .available && a.latest == "v1.1.0")
        let f = try decode(UpdateCheck.self, #"{"ok":true,"status":"failed","installed":"v1.0.0","latest":null}"#)
        #expect(f.status == .failed && f.latest == nil)
        let c = try decode(UpdateCheck.self, #"{"ok":true,"status":"current","installed":"v1.0.0","latest":"v1.0.0"}"#)
        #expect(c.status == .current)
        let n = try decode(UpdateCheck.self, #"{"ok":true,"status":"current","installed":null,"latest":null}"#)
        #expect(n.status == .current && n.installed == nil && n.latest == nil)
    }

    @Test func detect() throws {
        let d = try decode(DetectResult.self, """
        {"ok":true,
         "projects":[{"path":"/Users/me/Developer","repos":4},{"path":"/Users/me/Projects","repos":12}],
         "suggested":"/Users/me/Projects",
         "credentials":[{"path":"/Users/me/.ssh","present":true},{"path":"/Users/me/.pypirc","present":false}],
         "cloud":[{"id":"aws","path":"/Users/me/.aws","present":true,"usedByOpenCode":true,"reason":"opencode.json names amazon-bedrock"},
                  {"id":"gcloud","path":"/Users/me/.config/gcloud","present":false,"usedByOpenCode":false,"reason":null},
                  {"id":"azure","path":"/Users/me/.azure","present":true,"usedByOpenCode":false,"reason":null}],
         "opencode":{"cli":null,"app":"/Applications/OpenCode.app"}}
        """)
        #expect(d.projects.map(\.repos) == [4, 12])
        #expect(d.suggested == "/Users/me/Projects")
        #expect(d.credentials.count == 2 && d.credentials[0].present)
        #expect(d.cloud.map(\.provider) == [.aws, .gcloud, .azure])
        #expect(d.cloud[0].usedByOpenCode && d.cloud[0].reason != nil && d.cloud[1].reason == nil)
        #expect(d.opencode?.cli == nil)
        let empty = try decode(DetectResult.self, #"{"ok":true,"projects":[],"suggested":null,"credentials":[],"cloud":[]}"#)
        #expect(empty.suggested == nil && empty.opencode == nil)
    }

    @Test func cloudLogins() throws {
        let c = try decode(CloudLogins.self, #"{"ok":true,"aws":"on","gcloud":"off","azure":"off"}"#)
        #expect(c.aws == "on" && c.gcloud == "off")
    }

    @Test func doctor() throws {
        let d = try decode(DoctorReport.self, """
        {"ok":false,"checks":[
          {"harness":"installation","result":"ok","check":"engine files match the stamp"},
          {"harness":"opencode","result":"FAIL","check":"plugin is missing"},
          {"harness":"opencode","result":"warn","check":"no ripgrep"},
          {"harness":"pi","result":"skip","check":"not installed"},
          {"harness":"pi","result":"note","check":"something else"}]}
        """)
        #expect(!d.ok)
        #expect(d.checks.map(\.kind) == [.ok, .fail, .warn, .skip, .note])
        #expect(Set(d.checks.map(\.id)).count == 5)
    }

    @Test func errorEnvelope() throws {
        let e = try decode(ErrorEnvelope.self, #"{"ok":false,"error":"Not allowed.","code":"refused-sensitive"}"#)
        #expect(!e.ok && e.error == "Not allowed." && e.code == "refused-sensitive")
    }
}
