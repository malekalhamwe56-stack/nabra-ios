import NabraCore
import SwiftUI

/// Taught tasks, scheduled tasks and memory.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var instruction = ""
    @State private var time = Calendar.current.date(from: DateComponents(hour: 8)) ?? .now
    @State private var days: Set<Int> = []
    @State private var fact = ""

    var body: some View {
        NavigationStack {
            List {
                skills
                schedule
                memory
            }
            .navigationTitle(app.t("المهام والذاكرة", "Tasks and memory"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(app.t("تم", "Done")) { dismiss() } }
        }
    }

    private var skills: some View {
        Section {
            ForEach(app.saved.skills) { s in
                Button { app.run(s); dismiss() } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.name).font(.headline)
                        Text(app.t("\(s.steps.count) خطوات", "\(s.steps.count) steps")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .tint(.primary)
            }
            .onDelete { app.removeSkills(at: $0) }
            Button { app.startLesson(); dismiss() } label: { Label(app.t("علّمني مهمة جديدة", "Teach me a task"), systemImage: "record.circle") }
        } header: { Text(app.t("مهام علّمتني ياها", "Taught tasks")) } footer: {
            Text(app.t("اعملها مرة بالمتصفح قدامي، وبعيدها لما تقول اسمها.", "Do it once in the browser. I'll repeat it when you say its name."))
        }
    }

    private var schedule: some View {
        Section {
            ForEach(app.saved.tasks) { task in
                Toggle(isOn: Binding(get: { task.isOn }, set: { on in
                    app.editTasks { all in if let i = all.firstIndex(where: { $0.id == task.id }) { all[i].isOn = on } }
                })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.instruction)
                        Text(task.describe(app.language)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in app.editTasks { $0.remove(atOffsets: offsets) } }
            TextField(app.t("شو أعمل؟ مثلاً: لخصلي الأخبار", "What should I do? E.g. summarise the news"), text: $instruction)
            DatePicker(app.t("الوقت", "Time"), selection: $time, displayedComponents: .hourAndMinute)
            HStack(spacing: 6) {
                ForEach(1...7, id: \.self) { d in
                    Button(letters[d - 1]) { days.formSymmetricDifference([d]) }
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(days.contains(d) ? Color.teal : Color.gray.opacity(0.25), in: Circle())
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            Button(app.t("إضافة", "Add")) {
                let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                app.addTask(ScheduledTask(instruction: instruction, hour: c.hour ?? 8, minute: c.minute ?? 0, weekdays: days.count == 7 ? [] : days))
                instruction = ""
                days = []
            }
            .disabled(instruction.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: { Text(app.t("مهام مجدولة", "Scheduled tasks")) } footer: {
            Text(app.t("بيوصلك إشعار بالوقت، وضغطة وحدة بتشغّل المهمة. بدون أيام محددة يعني كل يوم. لتشتغل لحالها: تطبيق الاختصارات ← أتمتة ← Run a task in Nabra.",
                       "You get a notification at that time, and one tap runs it. No days selected means every day. To run without a tap: Shortcuts app → Automation → Run a task in Nabra."))
        }
    }

    private var letters: [String] { app.language == .ar ? ["ح", "ن", "ث", "ر", "خ", "ج", "س"] : ["S", "M", "T", "W", "T", "F", "S"] }

    private var memory: some View {
        Section {
            ForEach(app.saved.memory.facts, id: \.self) { Text($0) }
                .onDelete { offsets in app.editMemory { $0.remove(atOffsets: offsets) } }
            TextField(app.t("مثلاً: مدينتي أمستردام", "E.g. my city is Amsterdam"), text: $fact)
                .onSubmit { app.editMemory { try? $0.remember(fact) }; fact = "" }
            if !app.saved.memory.facts.isEmpty {
                Button(app.t("مسح الذاكرة كلها", "Erase all memory"), role: .destructive) { app.editMemory { $0.clear() } }
            }
        } header: { Text(app.t("ذاكرتي عنك", "What I remember")) } footer: {
            Text(app.t("محفوظة على هالجهاز بس. أو قول: «تذكر إني نباتي».", "Kept on this iPhone only. Or say “Remember that I'm vegetarian”."))
        }
    }
}
