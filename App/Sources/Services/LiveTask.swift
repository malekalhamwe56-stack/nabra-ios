import ActivityKit
import Foundation

/// What the Dynamic Island and Lock Screen show: a running task, or that the assistant is listening for its name.
@MainActor
final class LiveTask {
    typealias State = NabraActivityAttributes.ContentState
    typealias Labels = NabraActivityAttributes.Labels
    private var activity: Activity<NabraActivityAttributes>?
    private var began = Date.distantPast
    private var state = State(phase: .thinking, title: "", status: "", detail: "", step: 0)
    /// Not nil while the assistant waits to be called. The island then stays between tasks.
    private var resting: State?
    private var settle: Task<Void, Never>?

    /// iOS lets only an app in front start one, and ends each after eight hours. So it is renewed whenever Nabra is opened.
    func rest(title: String, status: String, labels: Labels) {
        let rest = State(phase: .standby, title: title, status: status, detail: "", step: 0)
        resting = rest
        if activity?.activityState != .active || began.timeIntervalSinceNow < -3600 {
            let old = activity
            activity = nil
            if let old { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            state = rest
            request(labels)
        } else { update { $0 = rest } }
    }

    func stopResting() {
        resting = nil
        if state.phase == .standby || state.phase == .listening { finish(.immediate) }
    }

    func start(goal: String, status: String, labels: Labels) {
        settle?.cancel()
        let new = State(phase: .thinking, title: String(goal.prefix(80)), status: status, detail: "", step: 0)
        if activity?.activityState == .active { return update { $0 = new } }
        state = new
        request(labels)
    }

    private func request(_ labels: Labels) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: NabraActivityAttributes(labels: labels), content: ActivityContent(state: state, staleDate: nil))
        began = .now
    }

    /// `opens` unfolds the island for a moment, the way Siri shows that it heard you.
    func update(opens: Bool = false, _ change: (inout State) -> Void) {
        settle?.cancel()
        let old = state
        change(&state)
        guard let activity, state != old else { return }
        let content = ActivityContent(state: state, staleDate: nil)
        let alert = opens ? AlertConfiguration(title: "\(state.title)", body: "\(state.status)", sound: .named("silence.wav")) : nil
        Task { await activity.update(content, alertConfiguration: alert) }
    }

    func end(_ phase: State.Phase, _ text: String) {
        guard activity != nil, state.phase != .standby else { return }
        update(opens: phase == .done && resting != nil) { $0.phase = phase; $0.detail = String(text.prefix(160)) }
        guard let resting else { return finish(.after(Date(timeIntervalSinceNow: phase == .done ? 60 : 10))) }
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.update { $0 = resting } }
        }
    }

    private func finish(_ dismissal: ActivityUIDismissalPolicy) {
        guard let activity else { return }
        self.activity = nil
        let content = ActivityContent(state: state, staleDate: nil)
        Task { await activity.end(content, dismissalPolicy: dismissal) }
    }

    /// Clears what a crash or restart left behind.
    static func clearLeftovers() {
        for a in Activity<NabraActivityAttributes>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    }
}
