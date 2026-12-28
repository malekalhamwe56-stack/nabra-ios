import ActivityKit
import AppIntents

/// What the Dynamic Island and Lock Screen show. Compiled into the app and the widget.
struct NabraActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable { case thinking, acting, waiting, paused, done, failed }
        var phase: Phase
        var status: String
        var detail: String
        var step: Int
    }
    var goal: String
    var stopLabel: String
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

@MainActor
enum StopBridge {
    /// The app fills this in at launch. It stays empty in the widget.
    static var stop: () -> Void = {}
}
