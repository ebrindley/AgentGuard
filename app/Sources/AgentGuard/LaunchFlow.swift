import AgentGuardCore
import AppKit

/// The launch sequence behind the splash: Agent Guard's own update, then the
/// launcher, whose stage lines drive the other three rows.
extension AppController {
    func beginLaunch(projects: [String]) {
        if openCodeRunning {
            bringOpenCodeToFront()
            return
        }
        // The launch under way takes them, as it does folders dropped meanwhile.
        guard !launchActive else { pendingProjects += projects; return }
        launchActive = true
        launchOpened = false
        stopRequested = false
        lastProjects = projects
        launch.reset()
        showSplash()
        launchTask = Task { await runLaunch(projects: projects) }
    }

    /// The user closed the splash before OpenCode opened. The launcher gets
    /// SIGTERM and up to 15 seconds to stop OpenCode and its server.
    func cancelLaunch() {
        launchTask?.cancel()
        openWatch?.cancel()
        launchActive = false
        pendingProjects = []
        if let waiting = updateAnswer {
            updateAnswer = nil
            waiting.resume(returning: false)
        }
        if !launchOpened, let child = launcher {
            stopRequested = true
            Task { await child.stop(timeout: 15) }
        }
    }

    /// From the "still starting" notice.
    func stopStartingOpenCode() {
        cancelLaunch()
        windows.close("splash")
    }

    /// Stops the launcher for a quit: SIGTERM, up to 15 seconds, then SIGKILL.
    func stopLauncher() async {
        guard let child = launcher else { return }
        stopRequested = true
        openWatch?.cancel()
        await child.stop(timeout: 15)
    }

    private func endWithProblem(_ problem: LaunchModel.Problem) {
        launch.fail()
        launch.problem = problem
        launchActive = false
    }

    private func runLaunch(projects: [String]) async {
        launch.activate(0)
        guard await agentGuardUpdateStep(), !Task.isCancelled else { return }
        launch.complete(through: 0)

        var projects = withPending(projects)
        if projects.isEmpty, await engine.projectQuery() == "ask" {
            launch.activate(1)
            guard let folder = await Pickers.chooseFolder(
                message: "Choose a project folder OpenCode may change. Drop more folders on Agent Guard to add them.",
                prompt: "Choose")
            else {
                launchActive = false
                windows.close("splash")
                return
            }
            projects = [folder.path]
        }
        guard !Task.isCancelled else { return }
        projects = withPending(projects)
        lastProjects = projects
        await runLauncher(projects: projects)
    }

    /// `projects` and the folders dropped on the Dock icon since the launch began.
    private func withPending(_ projects: [String]) -> [String] {
        takePending().reduce(into: projects) { if !$0.contains($1) { $0.append($1) } }
    }

    // MARK: Row 1: Agent Guard updates

    /// True to go on with the launch; false when the launch ended (a problem is
    /// shown, the user cancelled, or the app is relaunching).
    private func agentGuardUpdateStep() async -> Bool {
        let result: Result<EngineStatus, any Error>
        do { result = .success(try await engine.status()) } catch { result = .failure(error) }
        let status = try? result.get()
        // A launch cancelled during the probe goes no further.
        guard !Task.isCancelled else { return false }
        switch EngineAssessment.assess(result, bundledVersion: bundled?.version) {
        case .ready:
            break
        case .install:
            // An engine from before the native app, or an older one: the
            // bundled installer runs first, and its launcher is never started.
            guard let bundled else {
                endWithProblem(.failure("Agent Guard needs to update itself, but this copy has no installer. Download Agent Guard again.", details: nil))
                return false
            }
            launch.setDetail(0, "Updating Agent Guard")
            guard await runBundledInstaller(bundled) else { return false }
            launch.setDetail(0, nil)
        case .unreadable:
            endWithProblem(.failure("Agent Guard could not read its own state. Try again in a moment.", details: nil))
            return false
        }
        // The engine's setting is the one in effect, also when it was changed with
        // `agent-guard update-check`, so the app takes it rather than overriding it.
        if let current = status?.updateCheck, current == "on" || current == "off" {
            UserDefaults.standard.set(current == "on", forKey: Preferences.autoUpdate)
        }

        guard let latest = await ReleaseLookup.latestTag(), !Task.isCancelled else { return !Task.isCancelled }
        let installed = installedVersionForUpdates(engineVersion: status?.version ?? status?.tag)
        guard AGVersion.isOlder(installed, than: latest) else { return true }

        if !Preferences.autoUpdateEnabled {
            let bare = SelfUpdate.bareVersion(latest) ?? latest
            launch.setDetail(0, "Version \(bare) is available")
            launch.updateOffer = bare
            let install = await withCheckedContinuation { updateAnswer = $0 }
            launch.updateOffer = nil
            launch.setDetail(0, nil)
            if Task.isCancelled { return false }
            guard install else { return true }
        }
        let bare = SelfUpdate.bareVersion(latest) ?? latest
        launch.setDetail(0, "Updating to \(bare)")
        switch await installUpdate(tag: latest) {
        case .relaunching: return false
        case .done: launch.setDetail(0, nil); return true
        case .failed(let message):
            let sentence = message.hasSuffix(".") ? message : message + "."
            launch.setDetail(0, "\(sentence) Opening OpenCode anyway.")
            return true
        }
    }

    func answerUpdateOffer(install: Bool) {
        guard let waiting = updateAnswer else { return }
        updateAnswer = nil
        waiting.resume(returning: install)
    }

    /// A release build compares its own version; a development build, which
    /// updates the engine only, compares the engine's.
    func installedVersionForUpdates(engineVersion: String?) -> String {
        BundleInfo.teamIdentifier.isEmpty ? (engineVersion ?? "") : BundleInfo.version
    }

    enum UpdateOutcome: Equatable {
        case relaunching, done, failed(String)
    }

    /// A signed build replaces itself with the verified release and relaunches;
    /// a development build (no Team ID) updates the engine only.
    func installUpdate(tag: String) async -> UpdateOutcome {
        if BundleInfo.teamIdentifier.isEmpty {
            do {
                let result = try await engine.updateEngine()
                return result.status == 0 ? .done : .failed("The update did not finish.")
            } catch { return .failed(error.localizedDescription) }
        }
        guard paths.isInstalledLocation(Bundle.main.bundleURL) else {
            return .failed("Agent Guard must be in Applications to update itself.")
        }
        do {
            try await SelfUpdate.install(
                version: tag, teamID: BundleInfo.teamIdentifier,
                replacing: Bundle.main.bundleURL, currentVersion: BundleInfo.version)
        } catch { return .failed(error.localizedDescription) }
        relaunch(Bundle.main.bundleURL)
        return .relaunching
    }

    private func runBundledInstaller(_ bundled: BundledEngine) async -> Bool {
        let child = StreamingProcess()
        bundledInstaller = child
        defer { bundledInstaller = nil }
        var log = LauncherDiagnostics()
        var status: Int32 = -1
        do {
            for await event in try child.start(EngineClient.zsh, bundled.installArguments(), environment: BundledEngine.environment) {
                switch event {
                case .stdout(let line), .stderr(let line):
                    if case .stage(let id) = log.record(line) {
                        launch.setDetail(0, StageParser.progressText(forStage: id, update: true))
                    }
                case .exited(let s): status = s
                }
            }
        } catch {
            endWithProblem(.failure("The Agent Guard update could not start: \(error.localizedDescription)", details: nil))
            return false
        }
        guard status == 0 else {
            // A failed install has rolled back; the last stage it reached no longer describes it.
            launch.setDetail(0, nil)
            let message = log.lastLine ?? "The Agent Guard update stopped with status \(status)."
            endWithProblem(.failure(message, details: log.text))
            return false
        }
        return true
    }

    // MARK: Rows 2 to 4: the launcher

    private func runLauncher(projects: [String]) async {
        launch.activate(1)
        // Nothing below suspends before the launcher starts, so a launch
        // cancelled up to here never spawns it.
        guard !Task.isCancelled, launchActive else { return }
        let startedAt = Date()
        // OpenCode processes that exist before the launch are not this launch's.
        let detector = OpenDetector(
            openingAt: startedAt, launchedAt: startedAt,
            snapshot: Set(OpenCodeProcesses.current().map(\.pid)))
        launchDetector = detector
        ownedOpenCode = []
        let watcher = BlockWatcher(url: paths.eventsLog) { Notifier.shared.postBlocked() }
        blockWatcher = watcher
        diagnostics = LauncherDiagnostics()
        let child = StreamingProcess()
        let events: AsyncStream<ProcessEvent>
        do {
            events = try child.start(
                paths.launcher, EngineClient.launcherArguments(projects: projects),
                environment: EngineClient.launcherEnvironment(autoUpdate: Preferences.autoUpdateEnabled))
        } catch {
            blockWatcher = nil
            endWithProblem(.failure("OpenCode could not be started: \(error.localizedDescription)", details: nil))
            return
        }
        launcher = child

        var sawOpening = false
        for await event in events {
            switch event {
            case .stdout(let line), .stderr(let line):
                // The ring keeps the last lines and the last protocol error only,
                // so a long session adds nothing to memory.
                if case .stage(let id) = diagnostics.record(line) {
                    if id == "opening", !sawOpening {
                        sawOpening = true
                        openWatch = Task { await self.waitUntilOpen(child, detector: detector) }
                    }
                    handleStage(id)
                }
            case .exited(let status):
                openWatch?.cancel()
                launcher = nil
                launcherExited(status: status, sawOpening: sawOpening)
            }
        }
    }

    /// Moves on to the last row. A skipped update has completed its row already, and its note stays.
    private func leaveUpdateRow() {
        if launch.rows[2].state != .done { launch.setDetail(2, nil) }
        launch.complete(through: 2)
        launch.activate(3)
    }

    private func handleStage(_ id: String) {
        switch id {
        case "opencode-found", "opencode-update-check":
            launch.complete(through: 1)
            launch.activate(2)
        case "opencode-update-install":
            launch.setDetail(2, "Installing the OpenCode update")
        case "opencode-update-skipped":
            launch.setDetail(2, "The update could not be downloaded. Opening OpenCode anyway.")
            launch.complete(through: 2)
            launch.activate(3)
        case "opening":
            leaveUpdateRow()
        default:
            break
        }
    }

    /// OpenCode counts as open only on evidence (see `OpenDetector`), never on a
    /// timeout. After a minute without it the splash says it is still starting
    /// and shows the launcher's output; the wait goes on.
    private func waitUntilOpen(_ child: StreamingProcess, detector launchDetector: OpenDetector) async {
        let detector = OpenDetector(
            openingAt: Date(), launchedAt: launchDetector.launchedAt,
            snapshot: launchDetector.snapshot)
        var showingStill = false
        while !Task.isCancelled {
            let current = OpenCodeProcesses.current()
            claim(current, launcher: child)
            let verdict = detector.verdict(now: Date(), current: current)
            switch verdict {
            case .open:
                if child.isRunning { didOpen() }
                return
            case .stillStarting:
                if !showingStill {
                    showingStill = true
                    launch.setDetail(3, "Still starting…")
                }
                let problem = LaunchModel.Problem.stillStarting(details: diagnostics.text)
                if launch.problem != problem { launch.problem = problem }
            case .waiting:
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Remembers the new OpenCode processes that descend from the launcher.
    private func claim(_ current: [OpenCodeProcess], launcher child: StreamingProcess) {
        guard let detector = launchDetector, child.isRunning else { return }
        let mine = detector.ours(in: current, launcher: child.processIdentifier)
        for process in mine where !ownedOpenCode.contains(process) { ownedOpenCode.append(process) }
    }

    private func didOpen() {
        guard !launchOpened else { return }
        launchOpened = true
        launchActive = false
        pendingProjects = []
        launch.problem = nil
        launch.setDetail(3, nil)
        launch.complete(through: 3)
        openCodeRunning = true
        menuBarVisible = true
        if Preferences.notifyBlockedEnabled { Notifier.shared.requestAuthorization() }
        blockWatcher?.start()
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            if launch.problem == nil { windows.close("splash") }
        }
    }

    private func launcherExited(status: Int32, sawOpening: Bool) {
        blockWatcher?.stop()
        blockWatcher = nil
        let requested = stopRequested
        var failureMessage: String?
        var failureCode: EngineLine.ErrorCode?
        if case .error(let code, let message) = diagnostics.lastError {
            failureCode = code
            failureMessage = message
        }

        if launchOpened {
            // OpenCode quit. A non-zero status the user did not ask for is an error.
            launchOpened = false
            launchActive = false
            openCodeRunning = false
            menuBarVisible = false
            if status != 0, !requested {
                launch.fail(3)
                launch.problem = .failure(
                    failureMessage ?? "OpenCode stopped unexpectedly (status \(status)).", details: diagnostics.text)
                showSplash()
                return
            }
            windows.close("splash")
            evaluateQuit()
            return
        }
        // The launcher does not say when the update step ends, so any other failure is the last row's.
        if launch.rows[2].state == .active, failureCode != .updateFailed { leaveUpdateRow() }
        if status == 0, sawOpening {
            launchActive = false
            windows.close("splash")
            evaluateQuit()
            return
        }
        guard launchActive else { return }  // cancelled by the user
        let message = failureMessage ?? diagnostics.lastLine ?? "OpenCode stopped before it opened."
        switch failureCode {
        case .openCodeRunning: endWithProblem(.openCodeRunning(message))
        case .openCodeMissing: endWithProblem(.openCodeMissing(message))
        case .projectOff: endWithProblem(.projectOff(message))
        default: endWithProblem(.failure(message, details: diagnostics.text))
        }
    }

    // MARK: Check for Updates (menu)

    func checkForUpdates() {
        Task {
            let status = try? await engine.status()
            guard let latest = await ReleaseLookup.latestTag() else {
                Alerts.show("Agent Guard could not check for updates", "Check your internet connection and try again.", style: .warning)
                return
            }
            let installed = installedVersionForUpdates(engineVersion: status?.version ?? status?.tag)
            let bare = SelfUpdate.bareVersion(latest) ?? latest
            guard AGVersion.isOlder(installed, than: latest) else {
                Alerts.show("Agent Guard is up to date", installed.isEmpty ? "" : "You have version \(installed).")
                return
            }
            if openCodeRunning {
                Alerts.show("Version \(bare) is available", "Quit OpenCode, then open Agent Guard again to install it.")
                return
            }
            guard Alerts.ask("Version \(bare) is available", "Agent Guard will update and open again.", yes: "Update") else { return }
            switch await installUpdate(tag: latest) {
            case .relaunching: break
            case .done: Alerts.show("Agent Guard is updated", "")
            case .failed(let message): Alerts.show("Agent Guard could not update", message, style: .warning)
            }
        }
    }
}
