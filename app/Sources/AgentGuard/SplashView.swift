import SwiftUI

struct SplashView: View {
    let model: LaunchModel
    let controller: AppController

    var body: some View {
        VStack(spacing: 24) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(model.rows) { row in
                    SplashRow(row: row, model: model, controller: controller)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let problem = model.problem {
                ProblemView(problem: problem, controller: controller, model: model)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 44)
        .padding(.bottom, 32)
        .frame(width: 380)
        .animation(.smooth(duration: 0.3), value: model.problem)
    }
}

private struct SplashRow: View {
    let row: LaunchModel.Row
    let model: LaunchModel
    let controller: AppController

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            StatusGlyph(state: row.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .foregroundStyle(row.state == .pending ? .secondary : .primary)
                if let detail = row.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if row.id == 0, let offer = model.updateOffer {
                HStack(spacing: 8) {
                    Button("Not Now") { controller.answerUpdateOffer(install: false) }
                    Button("Update") { controller.answerUpdateOffer(install: true) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
                .accessibilityLabel("Version \(offer) is available")
            }
        }
        .animation(.smooth(duration: 0.25), value: row.detail)
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityState)
    }

    private var accessibilityState: String {
        switch row.state {
        case .pending: "Waiting"
        case .active: "In progress"
        case .done: "Done"
        case .failed: "Failed"
        }
    }
}

/// A spinner that settles into a checkmark.
private struct StatusGlyph: View {
    let state: LaunchModel.RowState

    var body: some View {
        ZStack {
            switch state {
            case .pending:
                Circle()
                    .strokeBorder(.quaternary, lineWidth: 1.5)
                    .frame(width: 14, height: 14)
                    .transition(.opacity)
            case .active:
                ProgressView()
                    .controlSize(.small)
                    .transition(.opacity)
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.green)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.orange)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .frame(width: 20, height: 20)
        .animation(.snappy(duration: 0.3), value: state)
    }
}

private struct ProblemView: View {
    let problem: LaunchModel.Problem
    let controller: AppController
    @Bindable var model: LaunchModel

    var body: some View {
        VStack(spacing: 12) {
            switch problem {
            case .openCodeRunning(let message):
                text("OpenCode is already open without protection.", message)
                Button("Quit and Reopen Protected") { controller.quitAndReopenProtected() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            case .openCodeMissing(let message):
                text("OpenCode is not installed.", message)
                Button("Download OpenCode") { NSWorkspace.shared.open(AppController.openCodeDownload) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            case .projectOff(let message):
                text("That folder is not on your list.", message)
                Button("Open Access") { controller.showAccess() }
                    .controlSize(.large)
            case .failure(let message, let details):
                text("Agent Guard could not open OpenCode.", message)
                detailsView(details)
                Button("Try Again") { controller.retryLaunch() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            case .stillStarting(let details):
                text("OpenCode is still starting.", "Agent Guard has not seen it open yet, so it is not calling it protected. It keeps waiting.")
                detailsView(details)
                Button("Stop") { controller.stopStartingOpenCode() }
                    .controlSize(.large)
            }
        }
    }

    @ViewBuilder
    private func detailsView(_ details: String?) -> some View {
        if let details, !details.isEmpty {
            DisclosureGroup("Show Details", isExpanded: $model.showDetails) {
                ScrollView {
                    Text(details)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
            .font(.callout)
        }
    }

    private func text(_ title: String, _ message: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.headline).multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
