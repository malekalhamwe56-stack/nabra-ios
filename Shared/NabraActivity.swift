import ActivityKit
import AppIntents

/// What the Dynamic Island and Lock Screen show. Compiled into the app and the widget.
struct NabraActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable { case standby, listening, thinking, acting, waiting, approval, paused, done, failed }
        var phase: Phase
        var title: String
        var status: String
        var detail: String
        var step: Int
    }
    struct Labels: Codable, Hashable { var stop, yes, no: String }
    var labels: Labels
}

/// Runs inside the app, even when pressed on the Lock Screen.
struct StopTaskIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Nabra"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        StopBridge.stop()
        return .result()
    }
}

/// The approval buttons on the Lock Screen and in the Dynamic Island.
struct AnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Nabra"
    static let isDiscoverable = false
    @Parameter(title: "Approve") var approve: Bool
    init() {}
    init(approve: Bool) { self.approve = approve }

    @MainActor
    func perform() async throws -> some IntentResult {
        AnswerBridge.answer(approve)
        return .result()
    }
}

@MainActor
enum AnswerBridge {
    static var answer: (Bool) -> Void = { _ in }
}

@MainActor
enum StopBridge {
    /// The app fills this in at launch. It stays empty in the widget.
    static var stop: () -> Void = {}
}
