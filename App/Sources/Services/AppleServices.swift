import EventKit
import NabraCore

/// Direct access to Reminders and Calendar: one call instead of ten taps.
actor AppleServices: DeviceServices {
    private let store = EKEventStore()

    func perform(_ action: AgentAction) async throws -> String {
        switch action {
        case .createReminder(let title, let due):
            guard try await store.requestFullAccessToReminders() else {
                throw ActionError("The user has not allowed access to Reminders")
            }
            guard let list = store.defaultCalendarForNewReminders() else { throw ActionError("There is no reminders list") }
            let reminder = EKReminder(eventStore: store)
            reminder.title = title
            reminder.calendar = list
            if let due {
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
                reminder.addAlarm(EKAlarm(absoluteDate: due))
            }
            try store.save(reminder, commit: true)
            return "Reminder saved"
        case .createEvent(let title, let start, let end):
            guard try await store.requestWriteOnlyAccessToEvents() else {
                throw ActionError("The user has not allowed access to Calendar")
            }
            let event = EKEvent(eventStore: store)
            event.title = title
            event.startDate = start
            event.endDate = end
            event.calendar = store.defaultCalendarForNewEvents
            try store.save(event, span: .thisEvent)
            return "Event saved"
        default:
            throw ActionError("Not a device service")
        }
    }
}
