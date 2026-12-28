import Foundation

/// "Every day at 8, summarise the news."
public struct ScheduledTask: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var instruction: String
    public var hour: Int
    public var minute: Int
    /// Calendar weekdays, 1 = Sunday. Empty means every day.
    public var weekdays: Set<Int>
    public var isOn: Bool

    public init(id: UUID = UUID(), instruction: String, hour: Int, minute: Int = 0, weekdays: Set<Int> = [], isOn: Bool = true) {
        self.id = id; self.instruction = instruction; self.hour = hour; self.minute = minute
        self.weekdays = weekdays; self.isOn = isOn
    }

    public static func == (a: Self, b: Self) -> Bool {
        (a.instruction, a.hour, a.minute, a.weekdays, a.isOn) == (b.instruction, b.hour, b.minute, b.weekdays, b.isOn)
    }

    /// One repeating trigger per weekday, or a single daily one.
    public var triggers: [DateComponents] {
        weekdays.isEmpty ? [DateComponents(hour: hour, minute: minute)]
            : weekdays.sorted().map { DateComponents(hour: hour, minute: minute, weekday: $0) }
    }

    public func describe(_ l: AppLanguage) -> String {
        let time = String(format: "%02d:%02d", hour, minute)
        guard !weekdays.isEmpty else { return l.pick("كل يوم \(time)", "Every day \(time)") }
        let ar = ["الأحد", "الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت"]
        let en = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let names = weekdays.sorted().filter { (1...7).contains($0) }.map { l.pick(ar[$0 - 1], en[$0 - 1]) }
        return names.joined(separator: l.pick("، ", ", ")) + " " + time
    }

    // MARK: Understanding speech

    private static let days: [String: Int] = [
        "احد": 1, "اثنين": 2, "تنين": 2, "ثلاثاء": 3, "تلاتا": 3, "اربعاء": 4, "اربعا": 4, "خميس": 5, "جمعه": 6, "سبت": 7,
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
    ]
    private static let numbers: [String: Int] = [
        "واحده": 1, "وحده": 1, "ثنتين": 2, "تنتين": 2, "ثانيه": 2, "ثلاثه": 3, "ثالثه": 3, "تلاته": 3, "اربعه": 4, "رابعه": 4, "خمسه": 5, "خامسه": 5,
        "سته": 6, "سادسه": 6, "سبعه": 7, "سابعه": 7, "ثمانيه": 8, "ثامنه": 8, "تمانيه": 8, "تمنيه": 8, "تسعه": 9, "تاسعه": 9,
        "عشره": 10, "عاشره": 10,
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
    ]
    private static let evening: Set<String> = ["pm", "evening", "night", "afternoon", "مساء", "مسا", "ليل", "ليلا", "عصر", "عصرا"]
    private static let morning: Set<String> = ["am", "morning", "صباح", "صباحا", "صبح"]
    private static let filler: Set<String> = ["ساعه", "عالساعه", "بالساعه", "ع", "على", "at", "o", "clock", "the", "in", "of"]

    /// Nil unless the text starts with "every"/"كل", names a day, a clear time and something to do.
    public static func parse(_ text: String) -> ScheduledTask? {
        let raw = text.split(whereSeparator: { $0.isWhitespace || "،,".contains($0) }).map(String.init)
        guard raw.count >= 4, let first = TextFold.words(raw[0]).first, first == "كل" || first == "every" else { return nil }
        guard let dayWord = TextFold.words(raw[1]).first else { return nil }
        var weekdays: Set<Int> = []
        if let d = days[dayWord] { weekdays = [d] }
        else if dayWord == "weekday" { weekdays = [2, 3, 4, 5, 6] }
        else if !["يوم", "day", "morning", "صباح", "صبح", "مساء", "ليله", "evening", "night"].contains(dayWord) { return nil }

        var isEvening = evening.contains(dayWord) || dayWord == "ليله", isMorning = morning.contains(dayWord)
        var hour: Int?, minute = 0
        var i = 2
        scan: while i < raw.count {
            let folded = TextFold.words(raw[i])
            let word = folded.joined(separator: " ")
            if hour == nil, let d = days[word] ?? (word.hasPrefix("و") ? days[String(word.dropFirst())] : nil) {
                weekdays = weekdays.union([d])
            } else if hour == nil, let t = time(raw[i]) {
                (hour, minute) = (t.hour, t.minute)
                isEvening = isEvening || t.pm; isMorning = isMorning || t.am
            } else if evening.contains(word) { isEvening = true }
            else if morning.contains(word) { isMorning = true }
            else if hour != nil, word == "ونص" { minute = 30 }
            else if hour != nil, word == "وربع" { minute = 15 }
            else if !(filler.contains(word) || word == "و" || word == "and") { break scan }
            i += 1
        }
        guard var h = hour, i < raw.count else { return nil }
        if isEvening, h < 12 { h += 12 } else if isMorning, h == 12 { h = 0 }
        guard (0...23).contains(h), (0...59).contains(minute) else { return nil }
        return ScheduledTask(instruction: raw[i...].joined(separator: " "), hour: h, minute: minute, weekdays: weekdays)
    }

    private static func time(_ word: String) -> (hour: Int, minute: Int, am: Bool, pm: Bool)? {
        let w = word.lowercased()
        if let n = TextFold.words(w).first.flatMap({ numbers[$0] }), !w.contains(":") { return (n, 0, false, false) }
        let pm = w.hasSuffix("pm"), am = w.hasSuffix("am")
        let parts = (pm || am ? String(w.dropLast(2)) : w).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isWholeNumber) }) else { return nil }
        let n = parts.compactMap { Int(TextFold.digits(String($0))) }
        return (n[0], n.count > 1 ? n[1] : 0, am, pm)
    }
}
