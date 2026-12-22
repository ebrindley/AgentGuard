import Foundation

/// One line of launcher or installer output, as the contract defines them:
/// `agent-guard-stage: <id>` and `agent-guard-error: <code>: <message>`.
public enum EngineLine: Sendable, Equatable {
    case stage(String)
    case error(code: ErrorCode, message: String)
    case other(String)

    public enum ErrorCode: String, Sendable, Equatable {
        case openCodeRunning = "opencode-running"
        case openCodeMissing = "opencode-missing"
        case updateFailed = "update-failed"
        case projectOff = "project-off"
        case other
    }
}

public enum StageParser {
    public static let stagePrefix = "agent-guard-stage:"
    public static let errorPrefix = "agent-guard-error:"

    public static func parse(_ line: String) -> EngineLine {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(stagePrefix) {
            let id = text.dropFirst(stagePrefix.count).trimmingCharacters(in: .whitespaces)
            return id.isEmpty ? .other(text) : .stage(id)
        }
        if text.hasPrefix(errorPrefix) {
            let rest = text.dropFirst(errorPrefix.count).trimmingCharacters(in: .whitespaces)
            // A code is only trusted when it is one the contract names; any
            // other text is the whole message under `other`.
            if let split = rest.range(of: ": ") ?? (rest.hasSuffix(":") ? rest.range(of: ":", options: .backwards) : nil),
               let code = EngineLine.ErrorCode(rawValue: String(rest[rest.startIndex..<split.lowerBound])) {
                return .error(code: code, message: String(rest[split.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            return .error(code: .other, message: rest)
        }
        return .other(text)
    }


    /// The installer's stages in the order it prints them.
    public static let installerStages = ["prepare", "assemble", "selftest", "switch", "verify", "finish"]

    /// A plain label for a stage id the installer or launcher printed. `update`
    /// is true when the installer replaces an installed engine.
    public static func label(forStage id: String, update: Bool = false) -> String {
        switch id {
        case "prepare": return "Getting ready"
        case "assemble": return update ? "Installing the Agent Guard update" : "Installing Agent Guard"
        case "selftest": return "Confirming configuration"
        case "switch": return "Activating protections"
        case "verify": return "Verifying activation"
        case "finish": return "Finishing up"
        case "opencode-found": return "Found OpenCode"
        case "opencode-update-check": return "Checked for OpenCode updates"
        case "opencode-update-install": return "Installing the OpenCode update"
        case "opencode-update-skipped": return "Skipped the OpenCode update"
        case "opening": return "Opening OpenCode"
        default:
            let words = id.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }
}

extension StageParser {
    /// An installer stage's label with its place among the stages, such as
    /// "Confirming configuration (3 of 6)"; a stage id the app does not know
    /// gets its label alone.
    public static func progressText(forStage id: String, update: Bool) -> String {
        let text = label(forStage: id, update: update)
        guard let index = installerStages.firstIndex(of: id) else { return text }
        return "\(text) (\(index + 1) of \(installerStages.count))"
    }
}

/// Installer progress from its stage lines. The installer prints one line as
/// each stage starts, so a stage line means the stages before it are done; the
/// end of the installer completes the bar. A stage id the app does not know moves
/// the bar a little without a fixed place.
public struct StageProgress: Sendable, Equatable {
    public private(set) var position = 0
    public private(set) var unknown = 0
    public private(set) var finished = false

    public init() {}

    public mutating func advance(to stage: String) {
        if let index = StageParser.installerStages.firstIndex(of: stage) {
            position = max(position, index + 1)
        } else {
            unknown += 1
        }
    }

    public mutating func finish() { finished = true }

    public var fraction: Double {
        if finished { return 1 }
        let total = Double(StageParser.installerStages.count)
        let base = Double(max(position - 1, 0)) / total
        // Half a stage into the current one, so the bar moves as each stage starts.
        let extra = position > 0 ? 0.5 / total : 0
        return min(0.95, base + extra + Double(min(unknown, 3)) * 0.01)
    }
}
