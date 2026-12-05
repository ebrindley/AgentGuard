import AgentGuardCore
import Foundation
@preconcurrency import UserNotifications

/// Posts "Agent Guard blocked something" with an Open Access action.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = Notifier()
    private static let category = "AG_BLOCKED"
    private static let openAccess = "AG_OPEN_ACCESS"

    private var available: Bool { BundleInfo.isAppBundle }

    func configure() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let action = UNNotificationAction(identifier: Self.openAccess, title: "Open Access", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [action], intentIdentifiers: [])
        ])
    }

    func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    func postBlocked() {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = "Agent Guard blocked something"
        content.body = "OpenCode tried to use a file or folder that is not on your list."
        content.categoryIdentifier = Self.category
        let request = UNNotificationRequest(identifier: "agent-guard-blocked", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    // Shown even while Agent Guard is the front app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { AppController.shared.showAccess() }
    }
}

/// Watches the advisory event file while OpenCode runs. The file is writable by
/// guarded sessions, so GuardEvents bounds and validates what it reads.
@MainActor
final class BlockWatcher {
    private let url: URL
    private var policy: BlockNotificationPolicy
    private var monitor: FileChangeMonitor?
    private let post: @MainActor () -> Void

    /// Events already in the file when the session starts never notify.
    init(url: URL, post: @escaping @MainActor () -> Void) {
        self.url = url
        self.post = post
        policy = BlockNotificationPolicy(baseline: GuardEvents.read(url))
    }

    func start() {
        guard monitor == nil else { return }
        let m = FileChangeMonitor(path: url.path, interval: 2) { [weak self] in
            Task { @MainActor in await self?.changed() }
        }
        m.start()
        monitor = m
    }

    func stop() {
        monitor?.stop()
        monitor = nil
    }

    private func changed() async {
        let url = url
        let events = await Task.detached { GuardEvents.read(url) }.value
        let notify = policy.shouldNotify(for: events)
        if notify, Preferences.notifyBlockedEnabled { post() }
    }
}
