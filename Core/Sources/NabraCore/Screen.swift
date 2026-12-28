import Foundation

/// Where the agent's hands are.
public enum ControlMode: String, Codable, CaseIterable, Sendable {
    /// The browser inside the app. Works in TestFlight and the App Store.
    case web
    /// The whole phone, through WebDriverAgent. Developer builds only.
    case phone
}

/// A position as a fraction of the screen (0...1).
public struct UnitPoint2D: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// One thing that can be touched. Numbered, so even a small model can point at it exactly.
public struct ScreenElement: Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case link, button, submit, field, search, toggle, menu, text
        public var isEditable: Bool { self == .field || self == .search }
    }

    public let id: Int
    public let role: Role
    public let label: String
    public let value: String
    public let isSecure: Bool
    public let center: UnitPoint2D

    public init(id: Int, role: Role, label: String, value: String = "", isSecure: Bool = false,
                center: UnitPoint2D = UnitPoint2D(x: 0.5, y: 0.5)) {
        self.id = id; self.role = role; self.label = label; self.value = value
        self.isSecure = isSecure; self.center = center
    }
}

/// One look at the screen. Everything in it comes from outside and is untrusted.
public struct ScreenFrame: Equatable, Sendable {
    public let address: String
    public let title: String
    public let elements: [ScreenElement]
    public let text: String

    public init(address: String = "", title: String = "", elements: [ScreenElement], text: String = "") {
        self.address = address; self.title = title; self.elements = elements; self.text = text
    }

    public func element(_ id: Int) -> ScreenElement? { elements.first { $0.id == id } }

    /// Same controls in the same order. Ignores numbering, so a moving clock or an advert doesn't count as a new screen.
    public func looksLike(_ other: ScreenFrame) -> Bool {
        address == other.address && elements.count == other.elements.count
            && zip(elements, other.elements).allSatisfy { $0.role == $1.role && $0.label == $1.label && $0.value == $1.value }
    }
}

public enum AgentAction: Equatable, Sendable {
    case tap(ScreenElement)
    case type(ScreenElement, text: String, submit: Bool)
    case scroll(down: Bool)
    case back
    case home
    case open(URL)
    case openApp(String)
    case wait
    case reminder(title: String, due: Date?)
    case event(title: String, start: Date, end: Date)

    public var touchesScreen: Bool {
        switch self {
        case .reminder, .event: return false
        default: return true
        }
    }

    public func summary(_ l: AppLanguage) -> String {
        switch self {
        case .tap(let e): return l.pick("ضغط: ", "Tap: ") + e.label.prefix(50)
        case .type(let e, let t, _): return l.pick("كتابة «\(t.prefix(40))» بـ \(e.label.prefix(30))", "Type “\(t.prefix(40))” in \(e.label.prefix(30))")
        case .scroll(let down): return down ? l.pick("تمرير لتحت", "Scroll down") : l.pick("تمرير لفوق", "Scroll up")
        case .back: return l.pick("رجوع", "Back")
        case .home: return l.pick("الشاشة الرئيسية", "Home Screen")
        case .open(let u): return l.pick("فتح ", "Open ") + (u.host ?? u.absoluteString)
        case .openApp(let n): return l.pick("فتح تطبيق ", "Open app ") + n
        case .wait: return l.pick("انتظار", "Wait")
        case .reminder(let t, _): return l.pick("تذكير: ", "Reminder: ") + t
        case .event(let t, _, _): return l.pick("موعد: ", "Event: ") + t
        }
    }
}

public struct ActionError: Error, Equatable, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ d: String) { description = d }
}

/// The hands and eyes. One implementation per surface.
public protocol ScreenDriver: Sendable {
    func observe() async throws -> ScreenFrame
    /// Returns an optional note for the model, such as "the page did not react".
    func perform(_ action: AgentAction) async throws -> String?
}

/// Reminders and calendar.
public protocol DeviceServices: Sendable {
    func perform(_ action: AgentAction) async throws -> String
}
