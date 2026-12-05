import AppKit
import SwiftUI

@main
struct AgentGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    // No @State anywhere in the app: the SDK in the Command Line Tools declares it
    // as a macro whose plugin ships only with Xcode. View state lives in the models.
    private let controller = AppController.shared

    var body: some Scene {
        MenuBarExtra(isInserted: Bindable(controller).menuBarVisible) {
            MenuContent(controller: controller)
        } label: {
            Image(systemName: "shield.lefthalf.filled")
                .accessibilityLabel("Agent Guard")
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { controller.checkForUpdates() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { controller.showSettings() }
                    .keyboardShortcut(",")
                Button("Access…") { controller.showAccess() }
                    .keyboardShortcut("a", modifiers: [.command, .option])
            }
            CommandGroup(replacing: .newItem) {}
        }
    }
}

private struct MenuContent: View {
    let controller: AppController

    var body: some View {
        Text("OpenCode is protected")
        Divider()
        Button("Access…") { controller.showAccess() }
        Button("Settings…") { controller.showSettings() }
        Button("Check for Updates") { controller.checkForUpdates() }
        Divider()
        Button("Quit Agent Guard") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Preferences.register()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppController.shared.start()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppController.shared.openFolders(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppController.shared.reopen()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppController.shared.terminationReply()
    }
}
