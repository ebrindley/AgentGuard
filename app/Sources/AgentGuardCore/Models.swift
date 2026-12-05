import Foundation

// Payloads of the engine's `--json` commands, as the contract defines them.
// Unknown keys are ignored and every nullable field is optional, so a newer
// engine does not break an older app.

public struct ErrorEnvelope: Codable, Sendable, Equatable {
    public var ok: Bool
    public var error: String?
    public var code: String?
}

public enum ListSection: String, Codable, Sendable, CaseIterable, Equatable {
    case allow, readonly, deny
}

public enum EntryIssue: Sendable, Equatable, Codable {
    case notAbsolute, refusedEssential, refusedSensitive, missing, hasTab
    case other(String)

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "has-tab": self = .hasTab
        case "not-absolute": self = .notAbsolute
        case "refused-essential": self = .refusedEssential
        case "refused-sensitive": self = .refusedSensitive
        case "missing": self = .missing
        default: self = .other(raw)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .hasTab: try c.encode("has-tab")
        case .notAbsolute: try c.encode("not-absolute")
        case .refusedEssential: try c.encode("refused-essential")
        case .refusedSensitive: try c.encode("refused-sensitive")
        case .missing: try c.encode("missing")
        case .other(let raw): try c.encode(raw)
        }
    }
}

public struct ListEntry: Codable, Sendable, Equatable, Identifiable {
    public var section: ListSection
    public var text: String
    public var path: String
    public var exists: Bool
    public var issue: EntryIssue?

    public var id: String { "\(section.rawValue)\u{0}\(text)" }

    public init(section: ListSection, text: String, path: String, exists: Bool, issue: EntryIssue? = nil) {
        self.section = section
        self.text = text
        self.path = path
        self.exists = exists
        self.issue = issue
    }
}

/// A DENY entry that covers an ALLOW or READ ONLY path, so the deny wins.
public struct ListOverride: Codable, Sendable, Equatable {
    public var deny: String
    public var covers: String
}

public struct ListResult: Codable, Sendable, Equatable {
    public var ok: Bool
    public var path: String
    public var project: Bool
    public var entries: [ListEntry]
    public var overrides: [ListOverride]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        path = try c.decode(String.self, forKey: .path)
        project = try c.decodeIfPresent(Bool.self, forKey: .project) ?? false
        entries = try c.decodeIfPresent([ListEntry].self, forKey: .entries) ?? []
        overrides = try c.decodeIfPresent([ListOverride].self, forKey: .overrides) ?? []
    }

    public init(ok: Bool, path: String, project: Bool, entries: [ListEntry], overrides: [ListOverride]) {
        self.ok = ok
        self.path = path
        self.project = project
        self.entries = entries
        self.overrides = overrides
    }
}

/// Result of `list add` and `list remove` (`entry` is absent for a remove).
public struct ListChange: Codable, Sendable, Equatable {
    public var ok: Bool
    public var changed: Bool?
    public var entry: ListEntry?
}

/// Result of `list project on|off`: whether the line changed and where it stands now.
public struct Acknowledgement: Codable, Sendable, Equatable {
    public var ok: Bool
    public var changed: Bool?
    public var project: Bool?
}

public struct OpenCodeStatus: Codable, Sendable, Equatable {
    public var cli: String?
    public var cliVersion: String?
    public var app: String?
    public var appVersion: String?
    public var appRunning: Bool
}

public enum CloudProvider: String, Codable, Sendable, CaseIterable, Equatable {
    case aws, gcloud, azure

    public var title: String {
        switch self {
        case .aws: "AWS"
        case .gcloud: "Google Cloud"
        case .azure: "Azure"
        }
    }
}

public struct EngineStatus: Codable, Sendable, Equatable {
    public var ok: Bool
    public var version: String?
    /// Null for an installation from a checkout.
    public var tag: String?
    public var release: String?
    public var harnesses: [String]?
    public var updateCheck: String?
    public var guardList: String?
    public var nativeApp: Bool?
    public var opencode: OpenCodeStatus?
    public var cloudLogins: [String: String]?
}

public struct UpdateCheck: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case available, current, failed }
    public var ok: Bool
    public var status: Status
    public var installed: String?
    public var latest: String?
}

public struct DetectedFolder: Codable, Sendable, Equatable, Identifiable {
    public var path: String
    public var repos: Int
    public var id: String { path }
    public init(path: String, repos: Int) { self.path = path; self.repos = repos }
}

public struct DetectedCredential: Codable, Sendable, Equatable, Identifiable {
    public var path: String
    public var present: Bool
    public var id: String { path }
    public init(path: String, present: Bool) { self.path = path; self.present = present }
}

public struct DetectedCloud: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var path: String
    public var present: Bool
    public var usedByOpenCode: Bool
    public var reason: String?

    public init(id: String, path: String, present: Bool, usedByOpenCode: Bool, reason: String?) {
        self.id = id; self.path = path; self.present = present
        self.usedByOpenCode = usedByOpenCode; self.reason = reason
    }

    public var provider: CloudProvider? { CloudProvider(rawValue: id) }
}

public struct DetectedOpenCode: Codable, Sendable, Equatable {
    public var cli: String?
    public var app: String?
}

public struct DetectResult: Codable, Sendable, Equatable {
    public var ok: Bool
    public var projects: [DetectedFolder]
    public var suggested: String?
    public var credentials: [DetectedCredential]
    public var cloud: [DetectedCloud]
    public var opencode: DetectedOpenCode?
}

public struct CloudLogins: Codable, Sendable, Equatable {
    public var ok: Bool
    public var aws: String?
    public var gcloud: String?
    public var azure: String?
}

/// `agent-guard doctor --json`: `checks` lists each result as ok, FAIL, skip,
/// warn or note (engine/agent-guard, doctor()).
public struct DoctorCheck: Codable, Sendable, Equatable, Identifiable {
    public enum Result: String, Sendable, Equatable {
        case ok, fail, skip, warn, note
    }

    public var harness: String?
    public var result: String
    public var check: String

    public var id: String { "\(harness ?? "")\u{0}\(result)\u{0}\(check)" }
    public var kind: Result { Result(rawValue: result.lowercased()) ?? .note }
}

public struct DoctorReport: Codable, Sendable, Equatable {
    public var ok: Bool
    public var checks: [DoctorCheck]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        checks = try c.decodeIfPresent([DoctorCheck].self, forKey: .checks) ?? []
    }
}
