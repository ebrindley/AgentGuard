import AgentGuardCore
import AppKit
import Observation
import SwiftUI

/// The app's one coordinator. It decides nothing about policy: the engine does.
/// It starts the launcher as its own child (so macOS keeps Agent Guard as the
/// responsible process for OpenCode's privacy prompts), shows what the engine
/// reports, and relays the user's choices to the CLI.
@MainActor @Observable
final class AppController {
    static let shared = AppController()
    static let openCodeDownload = URL(string: "https://opencode.ai/download")!

    let paths = AppPaths()
    @ObservationIgnored let engine: EngineClient
    @ObservationIgnored let bundled: BundledEngine?
    @ObservationIgnored let windows = WindowRegistry()
    let launch = LaunchModel()
    let health: HealthModel

    /// True while OpenCode, started by this app, is open.
    var openCodeRunning = false
    /// Drives the menu bar item.
    var menuBarVisible = false

    // Launch state. `launchActive` covers the time from the start of a launch to
    // OpenCode opening, or to a failure.
    @ObservationIgnored var launcher: StreamingProcess?
    @ObservationIgnored var launchTask: Task<Void, Never>?
    @ObservationIgnored var launchActive = false
    @ObservationIgnored var launchOpened = false
    /// Set when Agent Guard itself asked the launcher to stop.
    @ObservationIgnored var stopRequested = false
    @ObservationIgnored var openWatch: Task<Void, Never>?
    /// The OpenCode processes that existed before the current launch, and how to
    /// tell this launch's from them. Nil until a launch has started.
    @ObservationIgnored var launchDetector: OpenDetector?
    /// New OpenCode processes seen to descend from the launcher, kept for after
    /// the launcher exits and they are reparented.
    @ObservationIgnored var ownedOpenCode: [OpenCodeProcess] = []
    @ObservationIgnored var diagnostics = LauncherDiagnostics()
    @ObservationIgnored var reopening = false
    @ObservationIgnored var lastProjects: [String] = []
    @ObservationIgnored var updateAnswer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var blockWatcher: BlockWatcher?
    /// Folders dropped on the Dock icon that no launch has taken yet.
    @ObservationIgnored var pendingProjects: [String] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var setup: SetupModel?
    /// The installer that runs when a launch finds an older engine.
    @ObservationIgnored var bundledInstaller: StreamingProcess?
    @ObservationIgnored private var savingUpdateSetting: Task<Void, Never>?

    private init() {
        engine = EngineClient(paths: paths)
        bundled = BundledEngine.locate(in: BundleInfo.resources.appending(path: "engine"))
        health = HealthModel(engine: engine)
    }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        Notifier.shared.configure()
        windows.onAnyClose = { [weak self] in self?.evaluateQuit() }
        // A folder dropped on the Dock icon arrives just after launch.
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            await begin()
        }
    }

    private func begin() async {
        if BundleInfo.isAppBundle, AppMover.shouldOffer(bundle: Bundle.main.bundleURL, paths: paths) {
            if await offerMove() { return }
        } else if BundleInfo.isAppBundle, !BundleInfo.teamIdentifier.isEmpty {
            if keepOneCopy() { return }
        }
        if paths.engineInstalled {
            beginLaunch(projects: takePending())
        } else {
            showSetup()
        }
    }

    func takePending() -> [String] {
        defer { pendingProjects = [] }
        return pendingProjects
    }

    // MARK: Move to Applications, one copy

    /// Returns true when the app copied itself and is relaunching, or quits. A
    /// release build must be installed to run, so it offers Move or Quit; a
    /// development build may also run where it is.
    private func offerMove() async -> Bool {
        let release = !BundleInfo.teamIdentifier.isEmpty
        let destination = paths.preferredApp()
        let alert = NSAlert()
        alert.messageText = "Move Agent Guard to Applications?"
        alert.informativeText = "Agent Guard runs and updates itself from \(PathDisplay.parent(destination.path)). It copies itself there, removes this copy and opens again."
        alert.icon = NSApp.applicationIconImage
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: release ? "Quit" : "Not Now")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            if release { NSApp.terminate(nil); return true }
            return false
        }
        do {
            try await AppMover.install(from: Bundle.main.bundleURL, to: destination)
        } catch AppMover.Failure.refused(let refusal) {
            // The installed copy is newer or better signed: keep it and offer to open it.
            if Alerts.ask("Agent Guard is already in Applications", "\(refusal.message) Open that one instead?", yes: "Open Installed Agent Guard", no: release ? "Quit" : "Cancel") {
                relaunch(destination)
                return true
            }
            if release { NSApp.terminate(nil); return true }
            return false
        } catch {
            Alerts.show("Agent Guard could not move itself", error.localizedDescription, style: .warning)
            if release { NSApp.terminate(nil); return true }
            return false
        }
        removeSource()
        relaunch(destination)
        return true
    }

    /// After a move, the copy it came from goes to the Trash. A disk image cannot
    /// be changed, so the user is asked to eject it instead.
    private func removeSource() {
        let source = AppCopies.originalURL(of: Bundle.main.bundleURL)
        if AppCopies.onOtherVolume(source) {
            Alerts.show("Eject the Agent Guard disk image", "Agent Guard is now in Applications. You can eject the disk image in Finder.")
            return
        }
        guard AppMover.Facts.read(source).bundleID == AppPaths.bundleID else { return }
        if !AppCopies.trash([source]).isEmpty {
            Alerts.show("Remove the old copy of Agent Guard", "Agent Guard is now in Applications. Delete the copy at \(PathDisplay.abbreviated(source.path)).")
        }
    }

    /// Returns true when a newer installed copy is opening instead. Otherwise any
    /// other copy in /Applications or ~/Applications goes to the Trash.
    private func keepOneCopy() -> Bool {
        let running = Bundle.main.bundleURL
        let others = AppCopies.others(than: running, paths: paths)
        guard !others.isEmpty else { return false }
        switch AppCopies.plan(running: running, facts: AppMover.Facts.read(running), others: others, preferred: paths.preferredApp()) {
        case .switchTo(let newer):
            relaunch(newer)
            return true
        case .keep(let remove):
            let kept = AppCopies.trash(remove)
            if !kept.isEmpty {
                let list = kept.map { PathDisplay.abbreviated($0.path) }.joined(separator: ", ")
                Alerts.show("Remove the other copy of Agent Guard", "Agent Guard runs from \(PathDisplay.abbreviated(running.path)). Delete \(list), which Agent Guard could not move to the Trash.", style: .warning)
            }
            return false
        }
    }

    func relaunch(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", app.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: Windows

    func showSetup() {
        let model = SetupModel(paths: paths, bundled: bundled) { [weak self] in self?.setupFinished() }
        setup = model
        windows.shouldClose["setup"] = { !model.isInstalling }
        windows.present(id: "setup", title: "Set Up Agent Guard", size: NSSize(width: 600, height: 560)) {
            SetupView(model: model)
        }
    }

    private func setupFinished() {
        // Start the launch first, so the app is never without a window or a launch.
        beginLaunch(projects: takePending())
        setup = nil
        windows.close("setup")
    }

    func showSplash() {
        // Closing the splash cancels the launch, which must not happen while the
        // installer runs. Quitting asks first and leaves the splash open.
        windows.shouldClose["splash"] = { [weak self] in self?.bundledInstaller?.isRunning != true }
        windows.didClose["splash"] = { [weak self] in self?.splashClosed() }
        windows.present(id: "splash", title: "Agent Guard", size: NSSize(width: 380, height: 280), chrome: .splash) {
            SplashView(model: self.launch, controller: self)
        }
    }

    func showAccess() {
        guard paths.engineInstalled else { return }
        if windows.isVisible("access") {
            windows.present(id: "access", title: "Access", size: .zero) { EmptyView() }
            return
        }
        let model = AccessModel(engine: engine)
        windows.didClose["access"] = { model.stop() }
        windows.present(
            id: "access", title: "Access", size: NSSize(width: 640, height: 560),
            chrome: .resizable, minSize: NSSize(width: 540, height: 420)
        ) { AccessView(model: model, controller: self) }
    }

    func showSettings() {
        windows.present(
            id: "settings", title: "Agent Guard Settings", size: NSSize(width: 520, height: 520),
            chrome: .resizable, minSize: NSSize(width: 480, height: 420)
        ) { SettingsView(controller: self, health: self.health) }
    }

    private func splashClosed() {
        if launchActive { cancelLaunch() }
    }

    /// Quits when nothing is left: OpenCode is closed and no window is open.
    func evaluateQuit() {
        guard !openCodeRunning, !launchActive, !reopening, !windows.anyVisible else { return }
        NSApp.terminate(nil)
    }

    // MARK: Folders dropped on the Dock icon

    func openFolders(_ urls: [URL]) {
        let folders = urls.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }.map { $0.standardizedFileURL.path }
        guard !folders.isEmpty else { return }
        guard started else { pendingProjects += folders; return }
        if openCodeRunning {
            // OpenCode is one process for all projects; a running one cannot take
            // another folder, so show it.
            bringOpenCodeToFront()
        } else if !paths.engineInstalled || launchActive {
            pendingProjects += folders
        } else {
            beginLaunch(projects: folders)
        }
    }

    /// The Dock icon was clicked while the app was already running.
    func reopen() {
        if openCodeRunning {
            bringOpenCodeToFront()
        } else if !launchActive, !windows.anyVisible {
            if paths.engineInstalled { beginLaunch(projects: []) } else { showSetup() }
        }
    }

    func bringOpenCodeToFront() {
        NSRunningApplication.runningApplications(withBundleIdentifier: AppPaths.openCodeBundleID).first?.activate()
    }

    // MARK: OpenCode

    /// Asks OpenCode to quit and waits. Never forces it: unsaved work matters more.
    func quitOpenCode(timeout: TimeInterval) async -> Bool {
        let id = AppPaths.openCodeBundleID
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    /// The running OpenCode processes this launch started, and only those. An
    /// OpenCode that was already open, or that the user opened meanwhile, is
    /// never in the list.
    func ourOpenCodeApps() -> [NSRunningApplication] {
        guard let detector = launchDetector else { return [] }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: AppPaths.openCodeBundleID)
        let current = apps.map { OpenCodeProcess(pid: $0.processIdentifier, started: ProcessQuery.startTime(of: $0.processIdentifier)) }
        let mine = Set(detector.ours(
            in: current, launcher: launcher?.processIdentifier, owned: ownedOpenCode).map(\.pid))
        return apps.filter { mine.contains($0.processIdentifier) }
    }

    /// Asks the OpenCode this launch started to quit, and waits. Leaves any other OpenCode alone.
    func quitOurOpenCode(timeout: TimeInterval) async -> Bool {
        ourOpenCodeApps().forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ourOpenCodeApps().isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return ourOpenCodeApps().isEmpty
    }

    /// From the splash: OpenCode is open without protection. The user asked for
    /// that OpenCode to quit, so it is the one case that stops a foreign one.
    func quitAndReopenProtected() {
        launch.problem = nil
        launch.setDetail(1, "Waiting for OpenCode to quit")
        launch.activate(1)
        Task {
            if await quitOpenCode(timeout: 20) {
                retryLaunch()
            } else {
                launch.setDetail(1, nil)
                launch.problem = .failure("OpenCode did not quit. Save your work, quit it, then try again.", details: nil)
            }
        }
    }

    /// From Access and the menu: apply list changes to a running OpenCode.
    func quitAndReopenOpenCode() {
        guard !reopening else { return }
        reopening = true
        Task {
            defer { reopening = false }
            guard await quitOurOpenCode(timeout: 20) else {
                Alerts.show("OpenCode did not quit", "Save your work in OpenCode, quit it, then try again.", style: .warning)
                return
            }
            for _ in 0..<40 where launcher != nil { try? await Task.sleep(for: .milliseconds(250)) }
            beginLaunch(projects: [])
        }
    }

    func retryLaunch() { beginLaunch(projects: lastProjects) }

    // MARK: Quitting

    /// Quitting Agent Guard also quits OpenCode: OpenCode's output goes through
    /// a pipe this app holds, and a closed pipe would break it. The launcher gets
    /// SIGTERM and up to 15 seconds to stop OpenCode and its server.
    func terminationReply() -> NSApplication.TerminateReply {
        if let installer = [setup?.process, bundledInstaller].compactMap(\.self).first(where: \.isRunning) {
            guard !Alerts.ask(
                "Agent Guard is still installing", "If you quit now, the installation stops partway and may have to run again.",
                yes: "Keep Installing", no: "Quit Anyway") else { return .terminateCancel }
            launchTask?.cancel()
            launchActive = false
            Task {
                await installer.stop(timeout: 15)
                // The installer can finish, and a launch begin, while the question is open.
                await stopLauncher()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        guard openCodeRunning || launcher != nil else { return .terminateNow }
        if openCodeRunning {
            let alert = NSAlert()
            alert.messageText = "Quit Agent Guard?"
            alert.informativeText = "OpenCode will quit too. Save your work in OpenCode first."
            alert.addButton(withTitle: "Quit Both")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        launchTask?.cancel()
        launchActive = false
        Task {
            await stopLauncher()
            // The launcher normally takes OpenCode down with it; anything of this
            // launch's that is left is asked to quit. Another OpenCode is not touched.
            let quit = await quitOurOpenCode(timeout: 5)
            if !quit {
                Alerts.show("OpenCode did not quit", "Quit OpenCode yourself, then quit Agent Guard again.", style: .warning)
            }
            NSApp.reply(toApplicationShouldTerminate: quit)
        }
        return .terminateLater
    }

    // MARK: Preferences

    /// Saves the update setting in the engine too, whose own switch also gates
    /// OpenCode Desktop updates in app mode. The next launch takes the engine's
    /// value, so a failure is shown and the switch goes back.
    func setAutoUpdate(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Preferences.autoUpdate)
        let previous = savingUpdateSetting
        savingUpdateSetting = Task {
            await previous?.value
            do {
                try await engine.setUpdateCheck(on)
            } catch {
                if Preferences.autoUpdateEnabled == on { UserDefaults.standard.set(!on, forKey: Preferences.autoUpdate) }
                Alerts.show("The update setting was not saved", error.localizedDescription, style: .warning)
            }
        }
    }
}
