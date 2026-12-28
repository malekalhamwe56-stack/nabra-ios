import AppIntents
import SwiftUI
import UserNotifications

@main
struct NabraApp: App {
    @UIApplicationDelegateAdaptor(Launch.self) private var launch
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            SessionView()
                .environment(AppModel.shared)
                .environment(\.layoutDirection, AppModel.shared.language == .ar ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase) { _, new in AppModel.shared.sceneChanged(isActive: new == .active) }
    }
}

final class Launch: NSObject, UIApplicationDelegate {
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Must be set before launch ends, or the tap that opened the app is lost.
        UNUserNotificationCenter.current().delegate = Scheduler.shared
        _ = AppModel.shared
        return true
    }
}

/// For the Action Button and Siri.
struct TalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Nabra"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.startListening()
        return .result()
    }
}

/// For automations in the Shortcuts app, which can run at a set time without a tap.
struct RunTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a task in Nabra"
    static let openAppWhenRun = true
    @Parameter(title: "Task") var task: String

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.send(task)
        return .result()
    }
}

struct NabraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkIntent(), phrases: ["Talk to \(.applicationName)", "احكي مع \(.applicationName)"],
                    shortTitle: "Talk", systemImageName: "waveform")
    }
}
