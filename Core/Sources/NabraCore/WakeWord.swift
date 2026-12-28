import Foundation

/// The name the assistant answers to, and the ways the recognizer has been heard to write it.
public struct WakeWord: Codable, Equatable, Sendable {
    public var name: String
    public private(set) var aliases: [String] = []
    public init(name: String, aliases: [String] = []) { self.name = name; self.aliases = aliases }

    private static let greetings: Set<String> = [
        "مرحبا", "هلا", "هلو", "اهلا", "اهلين", "يا", "هاي", "هي", "سلام", "صباح", "مساء", "خير", "نور", "لو", "سمحت", "اسمع", "اسمعي", "طيب", "اوك",
        "hey", "hi", "hello", "ok", "okay", "yo", "good", "morning", "evening",
    ]

    /// Too short or too common a name would answer to half of every conversation.
    public var isUsable: Bool {
        let w = TextFold.words(name)
        return !w.isEmpty && w.joined().count >= 3 && !w.allSatisfy(Self.greetings.contains)
    }

    /// What was said after the name, empty when only the name was. Nil when nobody called.
    /// The name has to come first, or right after a greeting, so talking about it doesn't count.
    public func match(_ text: String) -> String? {
        let raw = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let said = raw.map { TextFold.words($0).joined() }
        for candidate in [name] + aliases {
            let wanted = TextFold.words(candidate)
            guard !wanted.isEmpty else { continue }
            for start in 0..<4 where start + wanted.count <= said.count {
                guard said[..<start].allSatisfy({ $0.isEmpty || Self.greetings.contains($0) }) else { break }
                let heard = said[start..<(start + wanted.count)]
                if zip(heard, wanted).allSatisfy(Self.sounds) {
                    return raw[(start + wanted.count)...].joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                }
            }
        }
        return nil
    }

    /// Keeps what the recognizer wrote when the person said the name on purpose.
    public mutating func learn(_ heard: String) -> Bool {
        let w = TextFold.words(heard).drop { Self.greetings.contains($0) }
        let alias = w.joined(separator: " ")
        guard (1...3).contains(w.count), alias.count >= 3 else { return false }
        if match(alias) == nil { aliases = Array((aliases + [alias]).suffix(8)) }
        return true
    }

    private static func sounds(_ heard: String, like name: String) -> Bool {
        // "يانبرة" is often written as one word.
        for h in heard.hasPrefix("يا") ? [heard, String(heard.dropFirst(2))] : [heard] {
            if h == name || (name.count >= 4 && stem(h) == stem(name)) || (name.count >= 6 && isOneOff(h, name)) { return true }
        }
        return false
    }

    /// The last vowel is a guess when a name is written down: نبرة، نبرا، نبري.
    private static func stem(_ w: String) -> String {
        var s = w
        while s.count > 2, let l = s.last, "اهيaeh".contains(l) { s.removeLast() }
        return s
    }

    /// At most one letter added, missing or different.
    private static func isOneOff(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        var i = 0
        while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
        var j = 0
        while j < min(x.count, y.count) - i, x[x.count - 1 - j] == y[y.count - 1 - j] { j += 1 }
        return max(x.count, y.count) - i - j <= 1
    }
}

/// Decides which of the things said in the room are meant for the assistant.
public struct WakeGate: Sendable {
    public enum Outcome: Equatable, Sendable { case ignore, greet, command(String) }
    public var word: WakeWord
    private var openUntil = Date.distantPast
    public init(word: WakeWord) { self.word = word }

    public func isOpen(at now: Date) -> Bool { now < openUntil }
    public mutating func open(until: Date) { openUntil = max(openUntil, until) }
    public mutating func close() { openUntil = .distantPast }

    /// `isAsking`: the assistant asked something and waits. `isBusy`: a task is running.
    public mutating func hear(_ text: String, at now: Date, isAsking: Bool, isBusy: Bool) -> Outcome {
        if let rest = word.match(text) { return rest.isEmpty ? .greet : .command(rest) }
        if isAsking { return .command(text) }
        // Talk in the room must not steer a running task. Stopping it is always allowed.
        if isBusy { return VoiceCommand.parse(text) == .stop ? .command(text) : .ignore }
        return isOpen(at: now) ? .command(text) : .ignore
    }
}
