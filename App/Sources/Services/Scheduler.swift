import Foundation
import NabraCore
import UserNotifications

/// iOS doesn't let apps run on their own at an exact time, so a notification comes and one tap runs the task.
final class Scheduler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Scheduler()
    @MainActor var onRun: (UUID) -> Void = { _ in }

    func allow() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func sync(_ tasks: [ScheduledTask], language: AppLanguage) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        for task in tasks where task.isOn {
            for (i, when) in task.triggers.enumerated() {
                let c = UNMutableNotificationContent()
                c.title = task.instruction
                c.body = language.pick("اضغط لتشغيل المهمة", "Tap to run")
                c.sound = .default
                c.interruptionLevel = .timeSensitive
                c.userInfo = ["task": task.id.uuidString]
                center.add(UNNotificationRequest(identifier: "\(task.id)-\(i)", content: c,
                                                 trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true)))
            }
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = (response.notification.request.content.userInfo["task"] as? String).flatMap(UUID.init) else { return }
        await MainActor.run { onRun(id) }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
