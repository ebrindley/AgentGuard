import AgentGuardCore
import Observation
import SwiftUI

extension ListSection {
    var accessTitle: String {
        switch self {
        case .allow: "Can change"
        case .readonly: "Read only"
        case .deny: "Blocked"
        }
    }

    var symbol: String {
        switch self {
        case .allow: "pencil"
        case .readonly: "eye"
        case .deny: "nosign"
        }
    }
}

/// The Guard List as the engine reports it. Every change goes through
/// `agent-guard list`; the model only reloads and shows the result.
@MainActor @Observable
final class AccessModel {
    let engine: EngineClient
    private(set) var list: ListResult?
    var loadError: String?
    var actionError: String?
    /// Something the engine's answer or the list means for the last change, in plain words.
    var notice: String?
    private(set) var loading = false
    /// Items chosen with + or dropped, waiting for the user to pick what they can do.
    var pending: [URL] = []
    var dropTargeted = false
    /// The projects folder Setup added to ALLOW, remembered in preferences.
    var rememberedFolder: String? = Preferences.projectsFolder

    @ObservationIgnored private var monitor: FileChangeMonitor?
    @ObservationIgnored private var reloadPending = false

    init(engine: EngineClient) { self.engine = engine }

    func start() {
        guard monitor == nil else { return }
        let m = FileChangeMonitor(path: engine.paths.guardList.path) { [weak self] in
            Task { @MainActor in await self?.reload() }
        }
        m.start()
        monitor = m
        Task { await reload() }
    }

    func stop() {
        monitor?.stop()
        monitor = nil
    }

    func reload() async {
        // Writes by this window fire the monitor too; one reload at a time is enough.
        guard !loading else { reloadPending = true; return }
        loading = true
        defer { loading = false }
        repeat {
            reloadPending = false
            do {
                list = try await engine.list()
                loadError = nil
            } catch {
                loadError = error.localizedDescription
            }
        } while reloadPending
    }

    func move(_ entry: ListEntry, to section: ListSection) async {
        guard entry.section != section else { return }
        await perform { _ = try await self.engine.add(section, path: entry.path) }
    }

    func remove(_ entry: ListEntry) async {
        await perform { _ = try await self.engine.remove(path: entry.path) }
    }

    func add(_ urls: [URL], as section: ListSection) async {
        await perform {
            for url in urls { _ = try await self.engine.add(section, path: url.path) }
        }
    }

    // MARK: Projects

    /// The remembered folder, or the one ALLOW entry the list has (the one Setup added).
    var projectsFolder: String? {
        list.flatMap { ProjectsFolder.recover(remembered: rememberedFolder, list: $0) }
    }

    /// What the engine's list says now: the `project` flag and whether the projects folder is under ALLOW.
    var scope: ProjectsScope? {
        list.map { ProjectsFolder.scope(of: $0, folder: projectsFolder) }
    }

    /// "Only the project I open" never needs the folder: `@project` turns on, and
    /// the notice asks for the folder when it is unknown. "Everything" needs it.
    func select(_ choice: ProjectsScope) async {
        var folder = projectsFolder
        var picked: String?
        if choice == .everything, folder == nil {
            guard let chosen = await pickProjectsFolder() else { return }
            picked = chosen
            folder = chosen
        }
        let target = folder
        let newlyPicked = picked
        await performReporting {
            let outcome = try await self.engine.applyProjectsScope(choice, folder: target)
            if let newlyPicked, !outcome.refused { self.remember(newlyPicked) }
            return outcome.notes
        }
    }

    /// Changing the folder moves its grant with it.
    func chooseProjectsFolder() async {
        guard let picked = await pickProjectsFolder() else { return }
        let old = projectsFolder
        await performReporting {
            let outcome = try await self.engine.moveProjectsFolder(from: old, to: picked)
            // A refused change keeps the old grant and the old preference.
            if !outcome.refused { self.remember(picked) }
            return outcome.notes
        }
    }

    private func pickProjectsFolder() async -> String? {
        await Pickers.chooseFolder(message: "Choose the folder that holds your projects.", prompt: "Choose")?.path
    }

    private func remember(_ folder: String) {
        rememberedFolder = folder
        Preferences.projectsFolder = folder
    }

    private func perform(_ work: () async throws -> Void) async {
        await performReporting { try await work(); return [] }
    }

    private func performReporting(_ work: () async throws -> [String]) async {
        actionError = nil
        notice = nil
        do {
            let notes = try await work()
            notice = notes.isEmpty ? nil : notes.joined(separator: " ")
        } catch { actionError = error.localizedDescription }
        await reload()
    }

    // MARK: Display

    static func issueText(_ issue: EntryIssue) -> String {
        switch issue {
        case .missing: "Not found"
        case .notAbsolute: "Needs a full path"
        case .refusedEssential: "Agent Guard needs this one, so it cannot be allowed"
        case .refusedSensitive: "Too sensitive to allow"
        case .hasTab: "The name has a tab in it"
        case .other: "Agent Guard ignores this entry"
        }
    }

    /// Warnings for one row from the engine's `overrides`.
    func warnings(for entry: ListEntry) -> [String] {
        guard let list else { return [] }
        var result: [String] = []
        for o in list.overrides {
            if entry.section == .deny, o.deny == entry.path {
                result.append("Also blocks \(PathDisplay.name(o.covers))")
            } else if entry.section != .deny, o.covers == entry.path {
                result.append("Blocked by \(PathDisplay.abbreviated(o.deny))")
            }
        }
        return result
    }
}
