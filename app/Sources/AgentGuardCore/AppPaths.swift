import Foundation

/// Fixed locations of the engine and the app (see docs/APP.md). `home` is
/// injectable so tests run against a disposable home.
public struct AppPaths: Sendable, Equatable {
    public static let bundleID = "io.github.ebrindley.agentguard"
    public static let openCodeBundleID = "ai.opencode.desktop"

    public let home: URL

    public init(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.home = home
    }

    public var engine: URL { home.appending(path: "Library/Application Support/AgentGuard", directoryHint: .isDirectory) }
    public var cli: URL { engine.appending(path: "current/bin/agent-guard") }
    public var launcher: URL { engine.appending(path: "current/bin/opencode-gui") }
    public var guardList: URL { home.appending(path: "Agent Guard/Guard List.txt") }
    public var eventsLog: URL { home.appending(path: ".cc-safety-net/logs/agent-guard-events.json") }
    public var applications: URL { home.appending(path: "Applications", directoryHint: .isDirectory) }
    public var installedApp: URL { applications.appending(path: "Agent Guard.app", directoryHint: .isDirectory) }

    /// The engine counts as installed when its CLI exists.
    public var engineInstalled: Bool { FileManager.default.fileExists(atPath: cli.path) }

    /// True when `bundle` is the copy in ~/Applications.
    public func isInstalledLocation(_ bundle: URL) -> Bool {
        bundle.resolvingSymlinksInPath().standardizedFileURL.path
            == installedApp.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

public enum PathDisplay {
    /// "/Users/me/Developer/x" -> "~/Developer/x"; other paths are unchanged.
    public static func abbreviated(_ path: String, home: String = NSHomeDirectory()) -> String {
        let h = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        if path == h { return "~" }
        if h != "/", path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }

    /// The last path component, or the whole path for "/".
    public static func name(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    /// The folder that holds the item, abbreviated.
    public static func parent(_ path: String, home: String = NSHomeDirectory()) -> String {
        abbreviated((path as NSString).deletingLastPathComponent, home: home)
    }
}
