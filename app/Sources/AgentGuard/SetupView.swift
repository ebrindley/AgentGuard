import AgentGuardCore
import SwiftUI

struct SetupView: View {
    @Bindable var model: SetupModel

    var body: some View {
        VStack(spacing: 0) {
            StepIndicator(current: model.step.rawValue)
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            Divider()
            ZStack {
                switch model.step {
                case .welcome: WelcomeStep()
                case .projects: ProjectsStep(model: model)
                case .blocked: BlockedStep(model: model)
                case .install: InstallStep(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.asymmetric(
                insertion: .move(edge: model.forward ? .trailing : .leading).combined(with: .opacity),
                removal: .move(edge: model.forward ? .leading : .trailing).combined(with: .opacity)))
            .id(model.step)
            .clipped()
            Divider()
            SetupFooter(model: model)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 600, height: 560)
        .task { await model.loadDetect() }
    }
}

private struct StepIndicator: View {
    let current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SetupModel.Step.allCases, id: \.rawValue) { step in
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(step.rawValue <= current ? Color.accentColor : Color.secondary.opacity(0.2))
                        if step.rawValue < current {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        } else {
                            Text("\(step.rawValue + 1)")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(step.rawValue == current ? Color.white : Color.secondary)
                        }
                    }
                    .frame(width: 20, height: 20)
                    Text(step.title)
                        .font(.callout)
                        .foregroundStyle(step.rawValue == current ? .primary : .secondary)
                }
                if step != SetupModel.Step.allCases.last {
                    Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of \(SetupModel.Step.allCases.count): \(SetupModel.Step(rawValue: current)?.title ?? "")")
    }
}

private struct SetupFooter: View {
    @Bindable var model: SetupModel

    var body: some View {
        HStack {
            if model.step != .welcome, !model.isInstalling, model.state != .done {
                Button("Back") { model.back() }
            }
            Spacer()
            switch (model.step, model.state) {
            case (.install, .failed):
                Button("Try Again") { Task { await model.install() } }
                    .keyboardShortcut(.defaultAction)
            case (.install, .applyFailed):
                Button("Try Again") { Task { await model.applyChoices() } }
                Button("Continue Anyway") { model.continueAnyway() }
                    .keyboardShortcut(.defaultAction)
            case (.install, _):
                EmptyView()
            default:
                Button("Continue") { model.next() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canContinue)
            }
        }
        .controlSize(.large)
    }
}

// MARK: - Steps

private struct StepHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.semibold))
            if let subtitle {
                Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WelcomeStep: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Welcome to Agent Guard").font(.largeTitle.weight(.semibold))
            Text("Agent Guard limits which folders and files OpenCode and Grok can change or read, and the list you set up here applies to both.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(32)
    }
}

private struct ProjectsStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepHeader(
                title: "Where are your projects?",
                subtitle: "OpenCode will be able to change files in the folder you pick.")
            if model.loadingDetect && model.detect == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if model.folderChoices.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder.badge.questionmark").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("No projects folder found.").font(.headline)
                    if model.canOfferDeveloper {
                        Button("Create ~/Developer") { model.createDeveloperFolder() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.folderChoices) { folder in
                        FolderRow(
                            folder: folder,
                            selected: model.selectedFolder == folder.path,
                            suggested: folder.path == model.detect?.suggested
                        ) { model.selectedFolder = folder.path }
                        if folder.id != model.folderChoices.last?.id { Divider().padding(.leading, 44) }
                    }
                }
                .background(.quinary, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Projects folder")
            }
            if let error = model.detectError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            Button("Choose another folder…") { Task { await model.chooseAnotherFolder() } }
            Spacer(minLength: 0)
        }
        .padding(28)
        .animation(.smooth(duration: 0.25), value: model.folderChoices)
    }
}

private struct FolderRow: View {
    let folder: DetectedFolder
    let selected: Bool
    let suggested: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(PathDisplay.abbreviated(folder.path)).fontWeight(.medium)
                        if suggested {
                            Text("Suggested")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Text(folder.repos == 1 ? "1 repository" : "\(folder.repos) repositories")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct BlockedStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "What stays blocked",
                subtitle: "OpenCode and Grok cannot read or change these.")
                .padding(.horizontal, 28)
                .padding(.top, 24)
            Form {
                Section("Always blocked") {
                    ForEach(model.lockedCredentials) { item in
                        LockedRow(title: PathDisplay.abbreviated(item.path))
                    }
                    LockedRow(title: "Files named .env or .env.*")
                }
                if !model.presentCloud.isEmpty {
                    Section {
                        ForEach(model.presentCloud) { cloud in
                            Toggle(isOn: Binding(
                                get: { model.cloudChoices[cloud.id] ?? false },
                                set: { model.cloudChoices[cloud.id] = $0 })
                            ) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(CloudProvider(rawValue: cloud.id)?.title ?? cloud.id)
                                    Text(cloud.reason ?? "OpenCode does not use it, so it stays blocked.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("Cloud logins")
                    } footer: {
                        Text("Turn one on only if OpenCode needs it. Off means blocked.")
                    }
                }
                Section("Also blocked") {
                    ForEach(model.extraDeny, id: \.self) { path in
                        HStack {
                            LockedRow(title: PathDisplay.abbreviated(path))
                            Button { model.removeExtra(path) } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help("Stop blocking this")
                                .accessibilityLabel("Remove \(PathDisplay.name(path))")
                        }
                    }
                    Button("Add more…") { Task { await model.addMore() } }
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct LockedRow: View {
    let title: String

    var body: some View {
        Label {
            Text(title).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: "lock.fill").foregroundStyle(.secondary)
        }
        .accessibilityLabel("\(title), blocked")
    }
}

private struct InstallStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)
            switch model.state {
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 36)).foregroundStyle(.orange)
                Text("Setup did not finish").font(.title2.weight(.semibold))
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                details
            case .applyFailed(let failures):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 36)).foregroundStyle(.orange)
                Text("Agent Guard is installed").font(.title2.weight(.semibold))
                Text("Some choices could not be saved. You can set them in Access.")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(failures, id: \.self) { Text($0).font(.callout) }
                }
            case .done:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity))
                Text("Agent Guard is ready").font(.title2.weight(.semibold))
            default:
                Text("Setting up Agent Guard").font(.title2.weight(.semibold))
                ProgressView(value: model.progress.fraction)
                    .frame(maxWidth: 320)
                    .animation(.smooth, value: model.progress.fraction)
                    .accessibilityLabel("Setup progress")
                Text(model.stageText).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(32)
        .animation(.smooth(duration: 0.3), value: model.state)
    }

    @ViewBuilder private var details: some View {
        if !model.log.isEmpty {
            DisclosureGroup("Show Details", isExpanded: $model.showDetails) {
                ScrollView {
                    Text(model.log)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
            }
            .frame(maxWidth: 440)
        }
    }
}
