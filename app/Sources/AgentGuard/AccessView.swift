import AgentGuardCore
import SwiftUI

struct AccessView: View {
    @Bindable var model: AccessModel
    let controller: AppController

    var body: some View {
        VStack(spacing: 0) {
            if let list = model.list {
                if let error = model.loadError {
                    // The list on screen is the last one read; say so while a reload is failing.
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("The list could not be refreshed, so this may be out of date. \(error)")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Try Again") { Task { await model.reload() } }
                    }
                    .padding(10)
                    .background(.orange.opacity(0.15))
                    .accessibilityElement(children: .combine)
                }
                Form {
                    Section {
                        Picker("Projects", selection: Binding<ProjectsScope?>(
                            get: { model.scope == .neither ? nil : model.scope },
                            set: { value in if let value { Task { await model.select(value) } } })
                        ) {
                            Text("Everything in my projects folder").tag(Optional(ProjectsScope.everything))
                            Text("Only the project I open").tag(Optional(ProjectsScope.onlyOpened))
                        }
                        .pickerStyle(.radioGroup)
                        if let folder = model.projectsFolder {
                            LabeledContent("Projects folder", value: PathDisplay.abbreviated(folder))
                        }
                        if model.scope == .neither {
                            Text("Neither choice is on, so only the other folders below can be changed.")
                                .foregroundStyle(.secondary)
                        }
                        if let notice = model.notice {
                            Label(notice, systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Choose projects folder…") { Task { await model.chooseProjectsFolder() } }
                    } header: {
                        Text("Projects")
                    } footer: {
                        Text(list.project
                            ? "OpenCode Desktop also remembers folders you have opened before (agent-guard app-projects). While @project is on, as it is now, they are writable, whatever else is listed."
                            : "OpenCode Desktop also remembers folders you have opened before (agent-guard app-projects). They are not writable while @project is off, as it is now.")
                    }
                    Section {
                        if list.entries.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "tray").font(.title).foregroundStyle(.secondary)
                                Text("Nothing here yet").font(.headline)
                                Text("Add a file or folder with +, or drop one here.").foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        }
                        ForEach(list.entries) { entry in
                            EntryRow(entry: entry, model: model)
                        }
                    } header: {
                        Text("Files and folders")
                    }
                }
                .formStyle(.grouped)
            } else if let error = model.loadError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                    Text("The list could not be read").font(.headline)
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await model.reload() } }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 540, minHeight: 420)
        .overlay {
            if model.dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            model.pending = files
            return true
        } isTargeted: { model.dropTargeted = $0 }
        .confirmationDialog(
            model.pending.count == 1 ? "Add \"\(model.pending[0].lastPathComponent)\"" : "Add \(model.pending.count) items",
            isPresented: Binding(get: { !model.pending.isEmpty }, set: { if !$0 { model.pending = [] } }),
            titleVisibility: .visible
        ) {
            ForEach(ListSection.allCases, id: \.self) { section in
                Button(section.accessTitle) {
                    let urls = model.pending
                    model.pending = []
                    Task { await model.add(urls, as: section) }
                }
            }
            Button("Cancel", role: .cancel) { model.pending = [] }
        } message: {
            Text("What can OpenCode and Grok do with it?")
        }
        .task { model.start() }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.actionError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button { Task { await addFromPanel() } } label: { Image(systemName: "plus") }
                    .help("Add a file or folder")
                    .accessibilityLabel("Add a file or folder")
                Text("Changes apply the next time OpenCode opens.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if controller.openCodeRunning {
                    Button("Quit and Reopen OpenCode") { controller.quitAndReopenOpenCode() }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func addFromPanel() async {
        let urls = await Pickers.choose(
            message: "Choose files or folders to add.", prompt: "Add", files: true, folders: true, multiple: true)
        if !urls.isEmpty { model.pending = urls }
    }
}

private struct EntryRow: View {
    let entry: ListEntry
    let model: AccessModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.exists ? "folder" : "questionmark.folder")
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(PathDisplay.name(entry.path)).fontWeight(.medium).lineLimit(1)
                Text(PathDisplay.parent(entry.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let issue = entry.issue {
                    Badge(text: AccessModel.issueText(issue))
                }
                ForEach(model.warnings(for: entry), id: \.self) { Badge(text: $0) }
            }
            Spacer(minLength: 8)
            Picker("Access", selection: Binding(
                get: { entry.section },
                set: { value in Task { await model.move(entry, to: value) } })
            ) {
                ForEach(ListSection.allCases, id: \.self) { section in
                    Label(section.accessTitle, systemImage: section.symbol).tag(section)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityLabel("Access for \(PathDisplay.name(entry.path))")
            Button { Task { await model.remove(entry) } } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Remove from the list")
                .accessibilityLabel("Remove \(PathDisplay.name(entry.path))")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

private struct Badge: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .labelStyle(.titleAndIcon)
    }
}
