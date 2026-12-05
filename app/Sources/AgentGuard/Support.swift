import AgentGuardCore
import AppKit
import SwiftUI

enum Preferences {
    static let autoUpdate = "installUpdatesAutomatically"
    static let notifyBlocked = "notifyWhenBlocked"
    static let projectsFolderKey = "projectsFolder"

    /// The projects folder Setup added under ALLOW.
    static var projectsFolder: String? {
        get { UserDefaults.standard.string(forKey: projectsFolderKey) }
        set { UserDefaults.standard.set(newValue, forKey: projectsFolderKey) }
    }

    static func register() {
        UserDefaults.standard.register(defaults: [autoUpdate: true, notifyBlocked: true])
    }

    static var autoUpdateEnabled: Bool { UserDefaults.standard.bool(forKey: autoUpdate) }
    static var notifyBlockedEnabled: Bool { UserDefaults.standard.bool(forKey: notifyBlocked) }
}

/// What the running bundle says about itself (Info.plist keys from scripts/build-app.zsh).
enum BundleInfo {
    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    /// Empty in a development build, which then updates the engine only.
    static var teamIdentifier: String {
        (Bundle.main.object(forInfoDictionaryKey: "AGTeamIdentifier") as? String) ?? ""
    }

    static var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var resources: URL { Bundle.main.resourceURL ?? Bundle.main.bundleURL }
}

/// The OpenCode app's running processes as the system lists them.
enum OpenCodeProcesses {
    static func current() -> [OpenCodeProcess] {
        NSRunningApplication.runningApplications(withBundleIdentifier: AppPaths.openCodeBundleID).map {
            OpenCodeProcess(pid: $0.processIdentifier, started: ProcessQuery.startTime(of: $0.processIdentifier))
        }
    }
}

/// Open and save panels as async calls. Hidden files are always visible because
/// the paths that matter here (~/.ssh, ~/.aws, .env) are hidden.
@MainActor
enum Pickers {
    static func choose(
        message: String, prompt: String, files: Bool, folders: Bool, multiple: Bool, directory: URL? = nil
    ) async -> [URL] {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = prompt
        panel.canChooseFiles = files
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = multiple
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.canCreateDirectories = folders && !files
        panel.directoryURL = directory ?? FileManager.default.homeDirectoryForCurrentUser
        NSApp.activate()
        return await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.urls.map(\.standardizedFileURL) : [])
            }
        }
    }

    static func chooseFolder(message: String, prompt: String = "Choose") async -> URL? {
        await choose(message: message, prompt: prompt, files: false, folders: true, multiple: false).first
    }
}

/// Plain alerts.
@MainActor
enum Alerts {
    static func show(_ title: String, _ message: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    /// True when the first button was pressed.
    static func ask(_ title: String, _ message: String, yes: String, no: String = "Cancel") -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: no)
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Small windows that host SwiftUI. Each has an id; presenting an id again
/// brings the existing window forward.
@MainActor
final class WindowRegistry: NSObject, NSWindowDelegate {
    enum Chrome { case plain, splash, resizable }

    private var windows: [String: NSWindow] = [:]
    var shouldClose: [String: () -> Bool] = [:]
    var didClose: [String: () -> Void] = [:]
    var onAnyClose: (() -> Void)?

    var anyVisible: Bool { windows.values.contains { $0.isVisible } }

    func isVisible(_ id: String) -> Bool { windows[id]?.isVisible == true }

    func present<Content: View>(
        id: String, title: String, size: NSSize, chrome: Chrome = .plain, minSize: NSSize? = nil,
        @ViewBuilder content: () -> Content
    ) {
        if let existing = windows[id] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let host = NSHostingController(rootView: content())
        host.sizingOptions = chrome == .splash ? [.preferredContentSize] : []
        var style: NSWindow.StyleMask = [.titled, .closable]
        if chrome == .resizable { style.insert([.resizable, .miniaturizable]) }
        if chrome == .splash { style.insert(.fullSizeContentView) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier(id)
        if chrome == .splash {
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
        }
        if let minSize { window.contentMinSize = minSize }
        window.setContentSize(size)
        window.center()
        windows[id] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close(_ id: String) {
        guard let window = windows[id] else { return }
        window.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let id = sender.identifier?.rawValue else { return true }
        return shouldClose[id]?() ?? true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = window.identifier?.rawValue else { return }
        windows[id] = nil
        window.contentViewController = nil
        didClose[id]?()
        onAnyClose?()
    }
}
