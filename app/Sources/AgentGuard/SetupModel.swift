import AgentGuardCore
import Observation
import SwiftUI

/// First run: four steps in one window. The model collects the choices; the
/// engine decides what they mean.
@MainActor @Observable
final class SetupModel {
    enum Step: Int, CaseIterable {
        case welcome, projects, blocked, install

        var title: String {
            switch self {
            case .welcome: "Welcome"
            case .projects: "Projects"
            case .blocked: "Blocked"
            case .install: "Set Up"
            }
        }
    }

    enum InstallState: Equatable {
        case idle
        case installing
        case applying
        /// Installed, but some choices could not be saved.
        case applyFailed([String])
        case failed(String)
        case done
    }

    let paths: AppPaths
    let bundled: BundledEngine?
    private let onFinish: @MainActor () -> Void

    var step: Step = .welcome
    var forward = true

    // Step 2
    var detect: DetectResult?
    var detectError: String?
    var loadingDetect = false
    var selectedFolder: String?
    var customFolder: DetectedFolder?

    // Step 3
    var cloudChoices: [String: Bool] = [:]
    var extraDeny: [String] = []

    // Step 4
    var state: InstallState = .idle
    var progress = StageProgress()
    var stageText = "Getting ready"
    var log = ""
    var showDetails = false

    /// The installer, while it runs.
    private(set) var process: StreamingProcess?

    init(paths: AppPaths, bundled: BundledEngine?, onFinish: @escaping @MainActor () -> Void) {
        self.paths = paths
        self.bundled = bundled
        self.onFinish = onFinish
    }

    var isInstalling: Bool { state == .installing || state == .applying }

    // MARK: Step 2

    func loadDetect() async {
        guard detect == nil, !loadingDetect else { return }
        guard let script = bundled?.detectScript else {
            detectError = "This copy of Agent Guard is missing its folder finder. Download it again."
            return
        }
        loadingDetect = true
        defer { loadingDetect = false }
        do {
            let result = try await EngineClient.detect(script: script)
            detect = result
            detectError = nil
            selectedFolder = selectedFolder ?? result.suggested ?? result.projects.first?.path
            for cloud in result.cloud where cloud.present && cloudChoices[cloud.id] == nil {
                cloudChoices[cloud.id] = cloud.usedByOpenCode
            }
        } catch {
            detectError = error.localizedDescription
        }
    }

    /// Up to three found folders, the suggested one always among them, then the
    /// folder the user chose by hand.
    var folderChoices: [DetectedFolder] {
        var found = Array((detect?.projects ?? []).prefix(3))
        if let suggested = detect?.suggested, !found.contains(where: { $0.path == suggested }),
           let folder = detect?.projects.first(where: { $0.path == suggested }) {
            found[found.count - 1] = folder
        }
        if let custom = customFolder, !found.contains(where: { $0.path == custom.path }) { found.append(custom) }
        return found
    }

    var developerFolder: URL { paths.home.appending(path: "Developer", directoryHint: .isDirectory) }

    var canOfferDeveloper: Bool {
        folderChoices.isEmpty && !FileManager.default.fileExists(atPath: developerFolder.path)
    }

    func createDeveloperFolder() {
        do {
            try FileManager.default.createDirectory(at: developerFolder, withIntermediateDirectories: true)
            customFolder = DetectedFolder(path: developerFolder.path, repos: 0)
            selectedFolder = developerFolder.path
            detectError = nil
        } catch {
            detectError = "The folder could not be created: \(error.localizedDescription)"
        }
    }

    func chooseAnotherFolder() async {
        guard let url = await Pickers.chooseFolder(
            message: "Choose the folder that holds your projects. OpenCode will be able to change what is inside it.",
            prompt: "Choose") else { return }
        let repos = await Task.detached { Self.repoCount(in: url) }.value
        customFolder = DetectedFolder(path: url.path, repos: repos)
        selectedFolder = url.path
    }

    /// Folders at depth one or two that hold .git, as detect counts them.
    nonisolated static func repoCount(in folder: URL) -> Int {
        let fm = FileManager.default
        var count = 0
        let first = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for a in first {
            if fm.fileExists(atPath: a.appending(path: ".git").path) { count += 1; continue }
            let second = (try? fm.contentsOfDirectory(at: a, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            count += second.filter { fm.fileExists(atPath: $0.appending(path: ".git").path) }.count
        }
        return count
    }

    // MARK: Step 3

    /// Credential rows to show as locked. ~/.pypirc and ~/.password-store only when
    /// present. The cloud login folders have their own switches, so they are left out.
    var lockedCredentials: [DetectedCredential] {
        let cloudFolders = Set((detect?.cloud ?? []).map(\.path))
        return (detect?.credentials ?? []).filter { item in
            let name = PathDisplay.name(item.path)
            guard !cloudFolders.contains(item.path) else { return false }
            return item.present || !(name == ".pypirc" || name == ".password-store")
        }
    }

    var presentCloud: [DetectedCloud] { (detect?.cloud ?? []).filter(\.present) }

    func addMore() async {
        let urls = await Pickers.choose(
            message: "Choose files or folders OpenCode and Grok must not read or change.",
            prompt: "Block", files: true, folders: true, multiple: true)
        for url in urls where !extraDeny.contains(url.path) { extraDeny.append(url.path) }
    }

    func removeExtra(_ path: String) { extraDeny.removeAll { $0 == path } }

    // MARK: Navigation

    var canContinue: Bool {
        switch step {
        case .welcome, .blocked: true
        case .projects: selectedFolder != nil && !loadingDetect
        case .install: false
        }
    }

    func next() {
        guard let target = Step(rawValue: step.rawValue + 1), canContinue else { return }
        forward = true
        withAnimation(.smooth(duration: 0.3)) { step = target }
        if target == .install { Task { await install() } }
    }

    func back() {
        guard !isInstalling, let target = Step(rawValue: step.rawValue - 1) else { return }
        forward = false
        state = .idle
        withAnimation(.smooth(duration: 0.3)) { step = target }
    }

    // MARK: Step 4

    func install() async {
        guard let bundled, let selectedFolder else {
            state = .failed("This copy of Agent Guard has no installer. Download it again.")
            return
        }
        let folder = ProjectsFolder.setupPath(selectedFolder)
        state = .installing
        progress = StageProgress()
        stageText = StageParser.label(forStage: "prepare")
        log = ""
        let child = StreamingProcess()
        process = child
        var exitStatus: Int32 = -1
        var lastError: String?
        do {
            let events = try child.start(EngineClient.zsh, bundled.installArguments(projects: folder), environment: BundledEngine.environment)
            for await event in events {
                switch event {
                case .stdout(let line), .stderr(let line):
                    append(line)
                    switch StageParser.parse(line) {
                    case .stage(let id):
                        withAnimation(.smooth) { progress.advance(to: id) }
                        stageText = StageParser.label(forStage: id)
                    case .error(_, let message): lastError = message
                    case .other(let text): if !text.isEmpty { lastError = text }
                    }
                case .exited(let status): exitStatus = status
                }
            }
        } catch {
            state = .failed("The installer could not start: \(error.localizedDescription)")
            return
        }
        process = nil
        guard exitStatus == 0 else {
            state = .failed(lastError ?? "The installer stopped with status \(exitStatus).")
            return
        }
        withAnimation(.smooth) { progress.finish() }
        Preferences.projectsFolder = folder
        await applyChoices()
    }

    private func append(_ line: String) {
        if log.utf8.count < 200_000 { log += line + "\n" }
    }

    /// Cloud-login choices and extra DENY entries go through the installed CLI.
    func applyChoices() async {
        state = .applying
        stageText = "Saving your choices"
        let client = EngineClient(paths: paths)
        var failures: [String] = []
        // Every choice is written, on and off, so a retry matches the switches as they are now.
        for provider in CloudProvider.allCases {
            guard let choice = cloudChoices[provider.rawValue], presentCloud.contains(where: { $0.id == provider.rawValue }) else { continue }
            do { try await client.setCloudLogin(provider, on: choice) }
            catch { failures.append("\(provider.title) login: \(error.localizedDescription)") }
        }
        for path in extraDeny {
            do { try await client.add(.deny, path: path) }
            catch { failures.append("\(PathDisplay.abbreviated(path)): \(error.localizedDescription)") }
        }
        if failures.isEmpty {
            state = .done
            stageText = "Agent Guard is ready"
            try? await Task.sleep(for: .milliseconds(700))
            onFinish()
        } else {
            state = .applyFailed(failures)
        }
    }

    /// Continue after some choices could not be saved; they can be set in Access.
    func continueAnyway() { onFinish() }
}
