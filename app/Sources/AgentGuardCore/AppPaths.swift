import Foundation

/// Fixed locations of the engine and the app (see docs/APP.md). `home` is
/// injectable so tests run against a disposable home.
public struct AppPaths: Sendable, Equatable {
    public static let bundleID = "io.github.ebrindley.agentguard"
    public static let openCodeBundleID = "ai.opencode.desktop"

    public let home: URL
    /// The Mac's Applications folder, which tests replace.
    public let systemApplications: URL

    public init(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        systemApplications: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    ) {
        self.home = home
        self.systemApplications = systemApplications
    }

    public var engine: URL { home.appending(path: "Library/Application Support/AgentGuard", directoryHint: .isDirectory) }
    public var cli: URL { engine.appending(path: "current/bin/agent-guard") }
    public var launcher: URL { engine.appending(path: "current/bin/opencode-gui") }
    public var guardList: URL { home.appending(path: "Agent Guard/Guard List.txt") }
    public var eventsLog: URL { home.appending(path: ".cc-safety-net/logs/agent-guard-events.json") }
    public var applications: URL { home.appending(path: "Applications", directoryHint: .isDirectory) }
    public var userApp: URL { applications.appending(path: "Agent Guard.app", directoryHint: .isDirectory) }
    public var systemApp: URL { systemApplications.appending(path: "Agent Guard.app", directoryHint: .isDirectory) }
    /// The two places the app is installed, the Mac's Applications folder first.
    public var appLocations: [URL] { [systemApp, userApp] }

    /// Where a new copy goes: /Applications when this account can write it (an
    /// administrator can), else ~/Applications, so the copy can update itself.
    public func preferredApp(writable: (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) }) -> URL {
        writable(systemApplications) ? systemApp : userApp
    }

    /// The engine counts as installed when its CLI exists.
    public var engineInstalled: Bool { FileManager.default.fileExists(atPath: cli.path) }

    /// True when `bundle` is the copy in /Applications or ~/Applications.
    public func isInstalledLocation(_ bundle: URL) -> Bool {
        let path = bundle.resolvingSymlinksInPath().standardizedFileURL.path
        return appLocations.contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == path }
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
