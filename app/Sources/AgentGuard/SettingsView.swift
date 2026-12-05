import AgentGuardCore
import Observation
import SwiftUI

@MainActor @Observable
final class HealthModel {
    enum State { case idle, running, report(DoctorReport), failed(String) }

    private(set) var state: State = .idle
    let engine: EngineClient

    init(engine: EngineClient) { self.engine = engine }

    func run() async {
        state = .running
        do { state = .report(try await engine.doctor()) }
        catch { state = .failed(error.localizedDescription) }
    }
}

struct SettingsView: View {
    let controller: AppController
    let health: HealthModel
    @AppStorage(Preferences.autoUpdate) private var autoUpdate = true
    @AppStorage(Preferences.notifyBlocked) private var notify = true

    var body: some View {
        Form {
            Section {
                Toggle("Install updates automatically", isOn: $autoUpdate)
                    .onChange(of: autoUpdate) { _, value in controller.updatePreferenceChanged(value) }
                Toggle("Notify me when something is blocked", isOn: $notify)
            } footer: {
                Text("Updates cover Agent Guard and OpenCode.")
            }
            Section("Health") {
                HStack {
                    Button("Check Now") { Task { await health.run() } }
                        .disabled(isRunning)
                    if isRunning { ProgressView().controlSize(.small) }
                }
                switch health.state {
                case .idle, .running: EmptyView()
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .report(let report):
                    ForEach(report.checks) { check in
                        CheckRow(check: check)
                    }
                    if report.checks.isEmpty {
                        Text("Agent Guard returned no checks.").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Text("Agent Guard \(BundleInfo.version)").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 420)
    }

    private var isRunning: Bool {
        if case .running = health.state { return true }
        return false
    }
}

private struct CheckRow: View {
    let check: DoctorCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.check).fixedSize(horizontal: false, vertical: true)
                if let harness = check.harness, harness != "installation" {
                    Text(harness).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(resultWord): \(check.check)")
    }

    private var symbol: String {
        switch check.kind {
        case .ok: "checkmark.circle.fill"
        case .fail: "xmark.octagon.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .skip: "minus.circle"
        case .note: "info.circle"
        }
    }

    private var color: Color {
        switch check.kind {
        case .ok: .green
        case .fail: .red
        case .warn: .orange
        case .skip, .note: .secondary
        }
    }

    private var resultWord: String {
        switch check.kind {
        case .ok: "Passed"
        case .fail: "Failed"
        case .warn: "Warning"
        case .skip: "Skipped"
        case .note: "Note"
        }
    }
}
