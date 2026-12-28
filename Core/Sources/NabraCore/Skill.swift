import Foundation

/// One step the person showed.
public struct TaughtStep: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case open, tap, type, submit }
    public let kind: Kind
    public let role: ScreenElement.Role
    public let label: String
    /// Typed text, or the address for `open`. Always empty for private fields.
    public let text: String
    public let isSecure: Bool

    public init(_ kind: Kind, role: ScreenElement.Role = .button, label: String = "", text: String = "", isSecure: Bool = false) {
        self.kind = kind; self.role = role; self.label = label
        self.text = isSecure ? "" : text
        self.isSecure = isSecure
    }

    public var line: String {
        switch kind {
        case .open: return "open \(text)"
        case .tap: return "tap \"\(label)\""
        case .type: return isSecure ? "user fills \"\(label)\"" : "type \"\(text)\" in \"\(label)\""
        case .submit: return isSecure ? "user fills and submits \"\(label)\"" : "type \"\(text)\" in \"\(label)\" and submit"
        }
    }
}

/// A task learned from one demonstration.
public struct TaughtSkill: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var steps: [TaughtStep]
    public init(id: UUID = UUID(), name: String, steps: [TaughtStep]) { self.id = id; self.name = name; self.steps = steps }

    public var hint: String { steps.map(\.line).joined(separator: ", then ") }

    /// "شغّل <name>", "run <name>" or just the name.
    public func matches(_ spoken: String) -> Bool {
        let starters: Set<String> = ["شغل", "نفذ", "اعمل", "run", "start", "do"]
        var said = TextFold.words(spoken)
        if let f = said.first, starters.contains(f) { said.removeFirst() }
        let mine = TextFold.words(name)
        return !mine.isEmpty && said == mine
    }
}

/// Turns raw touches into a clean list of steps while the person demonstrates.
public struct SkillRecorder: Sendable {
    public private(set) var steps: [TaughtStep] = []
    private static let limit = 40

    public init(startingAt address: String) {
        if address.hasPrefix("https://") { steps = [TaughtStep(.open, text: address)] }
    }

    public mutating func add(_ step: TaughtStep) {
        guard steps.count < Self.limit, step.kind == .open || !step.label.isEmpty else { return }
        if let last = steps.last, last.label == step.label, step.kind != .open {
            // Tapping a field before typing, or typing before pressing return, is one step and not two.
            let absorbs = (step.kind == .type || step.kind == .submit) && (last.kind == .type || (last.kind == .tap && last.role.isEditable))
            if absorbs { steps.removeLast() }
            // Leaving the field after pressing return reports the same text again.
            else if last.kind == .submit, step.kind == .type { return }
        }
        // Focusing a field without typing is not a step of its own, unless typing follows and replaces it.
        if let last = steps.last, last.kind == .tap, last.role.isEditable { steps.removeLast() }
        steps.append(step)
    }

    public func finished() -> [TaughtStep] {
        guard let last = steps.last, last.kind == .tap, last.role.isEditable else { return steps }
        return Array(steps.dropLast())
    }
}

public enum ElementMatcher {
    /// Finds the control a taught step meant. Nil when it is missing or ambiguous: never guess with a finger.
    public static func find(_ step: TaughtStep, in frame: ScreenFrame) -> ScreenElement? {
        let wanted = TextFold.words(step.label)
        let sameKind = frame.elements.filter { $0.role == step.role || ($0.role.isEditable && step.role.isEditable) }
        let exact = sameKind.filter { TextFold.words($0.label) == wanted }
        // The same link often appears twice, for example picture and headline. The first one is what people press.
        if let first = exact.first { return exact.count == 1 || first.role == .link || first.role.isEditable ? first : nil }
        let set = Set(wanted)
        guard set.count >= 2 else { return nil }
        let close = sameKind.filter { e in
            let words = Set(TextFold.words(e.label))
            return Double(words.intersection(set).count) / Double(words.union(set).count) >= 0.6
        }
        return close.count == 1 ? close[0] : nil
    }
}
