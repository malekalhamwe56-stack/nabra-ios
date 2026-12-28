import ActivityKit
import Foundation

/// Mirrors the running task on the Dynamic Island and Lock Screen.
@MainActor
final class LiveTask {
    typealias State = NabraActivityAttributes.ContentState
    typealias Labels = NabraActivityAttributes.Labels
    private var activity: Activity<NabraActivityAttributes>?
    private var state = State(phase: .thinking, status: "", detail: "", step: 0)

    func start(goal: String, status: String, labels: Labels) {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        state = State(phase: .thinking, status: status, detail: "", step: 0)
        activity = try? Activity.request(attributes: NabraActivityAttributes(goal: String(goal.prefix(80)), labels: labels),
                                         content: ActivityContent(state: state, staleDate: nil))
    }

    func update(_ change: (inout State) -> Void) {
        let old = state
        change(&state)
        guard let activity, state != old else { return }
        let content = ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: 300))
        Task { await activity.update(content) }
    }

    func end(_ phase: State.Phase, _ text: String) {
        guard let activity else { return }
        self.activity = nil
        state.phase = phase
        state.detail = String(text.prefix(160))
        let content = ActivityContent(state: state, staleDate: nil)
        Task { await activity.end(content, dismissalPolicy: .after(Date(timeIntervalSinceNow: phase == .done ? 60 : 10))) }
    }

    /// Clears what a crash or restart left behind.
    static func clearLeftovers() {
        for a in Activity<NabraActivityAttributes>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    }
}
