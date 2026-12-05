import Observation
import SwiftUI

/// What the launch splash shows: four rows that go from waiting to a checkmark,
/// and the one problem that can stop the launch.
@MainActor @Observable
final class LaunchModel {
    enum RowState: Equatable { case pending, active, done, failed }

    struct Row: Identifiable, Equatable {
        let id: Int
        var title: String
        var state: RowState = .pending
        var detail: String?
    }

    enum Problem: Equatable {
        /// OpenCode is open and was not started by Agent Guard.
        case openCodeRunning(String)
        case openCodeMissing(String)
        /// A dropped folder needs "@project" under ALLOW; Access fixes it.
        case projectOff(String)
        case failure(String, details: String?)
        /// No sign of OpenCode a minute after the launcher said it was opening.
        case stillStarting(details: String)
    }

    static let titles = [
        "Checking for Agent Guard updates",
        "Finding OpenCode",
        "Checking for OpenCode updates",
        "Opening OpenCode, protected",
    ]

    var rows: [Row] = LaunchModel.titles.enumerated().map { Row(id: $0.offset, title: $0.element) }
    var problem: Problem?
    /// The release tag offered when automatic updates are off; the flow waits for a choice.
    var updateOffer: String?
    var showDetails = false

    func reset() {
        showDetails = false
        rows = Self.titles.enumerated().map { Row(id: $0.offset, title: $0.element) }
        problem = nil
        updateOffer = nil
    }

    func activate(_ index: Int) {
        guard rows.indices.contains(index), rows[index].state != .done else { return }
        rows[index].state = .active
    }

    /// Marks rows 0...index done.
    func complete(through index: Int) {
        for i in rows.indices where i <= index { rows[i].state = .done }
    }

    func setDetail(_ index: Int, _ text: String?) {
        guard rows.indices.contains(index) else { return }
        rows[index].detail = text
    }

    /// Marks the active row failed (or `index` when given).
    func fail(_ index: Int? = nil) {
        let i = index ?? rows.firstIndex { $0.state == .active } ?? 0
        guard rows.indices.contains(i) else { return }
        rows[i].state = .failed
    }
}
