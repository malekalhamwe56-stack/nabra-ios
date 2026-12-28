import Foundation

/// Preferences the person asked to keep. Only their own words get in: neither the model nor a page can write here.
public struct Memory: Codable, Equatable, Sendable {
    public private(set) var facts: [String] = []
    private static let limit = 100
    public init(facts: [String] = []) { self.facts = facts }

    public enum Refusal: Error, Equatable, Sendable { case secret, empty }

    public mutating func remember(_ fact: String) throws {
        let f = fact.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !f.isEmpty else { throw Refusal.empty }
        guard !Self.isSecret(f) else { throw Refusal.secret }
        let folded = TextFold.words(f)
        facts.removeAll { TextFold.words($0) == folded }
        facts.append(String(f.prefix(200)))
        if facts.count > Self.limit { facts.removeFirst(facts.count - Self.limit) }
    }

    /// Removes facts containing every given word. Returns what was removed.
    @discardableResult
    public mutating func forget(_ words: String) -> [String] {
        let wanted = Set(TextFold.words(words))
        guard !wanted.isEmpty else { return [] }
        let gone = facts.filter { wanted.isSubset(of: Set(TextFold.words($0))) }
        facts.removeAll(where: gone.contains)
        return gone
    }

    public mutating func remove(atOffsets offsets: IndexSet) {
        for i in offsets.sorted(by: >) where facts.indices.contains(i) { facts.remove(at: i) }
    }
    public mutating func clear() { facts = [] }

    /// The few facts worth sending with this goal: those sharing words with it, then the newest.
    public func relevant(to goal: String, limit: Int = 8) -> [String] {
        let words = Set(TextFold.words(goal)).filter { $0.count > 2 }
        return facts.enumerated()
            .map { (index: $0.offset, hits: words.intersection(TextFold.words($0.element)).count, fact: $0.element) }
            .sorted { ($0.hits, $0.index) > ($1.hits, $1.index) }
            .prefix(limit).map(\.fact)
    }

    static func isSecret(_ text: String) -> Bool {
        let secret: Set<String> = ["password", "passcode", "pin", "cvv", "iban", "باسورد", "سر", "السر", "سري", "سريه", "الرمز"]
        return !secret.isDisjoint(with: TextFold.words(text)) || TextFold.digits(text).count >= 12
    }
}

/// Requests the app understands by itself, without any model: instant, free and impossible to trick from a page.
public enum LocalRequest: Equatable, Sendable {
    case remember(String)
    case forget(String)
    case schedule(ScheduledTask)

    public static func parse(_ text: String) -> LocalRequest? {
        if let task = ScheduledTask.parse(text) { return .schedule(task) }
        if let fact = tail(of: text, after: [
            "تذكر اني", "تذكر أني", "تذكر إني", "تذكر انو", "تذكر إنو", "تذكر أن", "تذكر إن", "احفظ عندك", "احفظ اني", "احفظ إني", "احفظ أني", "احفظ انو", "احفظ إنو",
            "remember that", "remember i ", "remember my ",
        ]) { return .remember(fact) }
        if let words = tail(of: text, after: ["انسى اني", "انسى إني", "انسى أني", "انسى انو", "انسى إنو", "forget that", "forget i ", "forget my "]) {
            return .forget(words)
        }
        return nil
    }

    /// Keeps "I" and "my", which carry the meaning, and drops the command itself.
    private static func tail(of text: String, after starters: [String]) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let s = starters.first(where: { t.lowercased().hasPrefix($0) }) else { return nil }
        let rest = String(t.dropFirst(s.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        if s.hasSuffix(" i ") { return "I " + rest }
        if s.hasSuffix(" my ") { return "my " + rest }
        return rest
    }
}
