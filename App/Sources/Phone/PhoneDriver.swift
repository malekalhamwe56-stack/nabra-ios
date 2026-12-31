#if !targetEnvironment(simulator)
import NabraCore
import UIKit

/// Eyes and hands in every app. Reads controls by the names iOS gives VoiceOver and touches them like a finger.
actor PhoneDriver: ScreenDriver {
    private let link: PhoneLink
    private let me = Bundle.main.bundleIdentifier ?? ""
    private var catalog: AppCatalog?
    private var front = PhoneDriver.homeScreen
    private var backButton: ScreenElement?
    private static let homeScreen = "com.apple.springboard"

    init(link: PhoneLink) { self.link = link }

    func observe() async throws -> ScreenFrame {
        try await link.connect()
        // Nabra leaves before the first look: the screen reader waits for whatever is in front, and Nabra may be busy.
        if await Self.isActive() {
            try await link.home()
            for _ in 0..<20 where await Self.isActive() { try await Task.sleep(for: .milliseconds(100)) }
        }
        try? await link.stayAwake()
        var page = try await link.page()
        if page.app == me {
            // Never operate Nabra itself: it holds the approval buttons.
            try await link.home()
            try await Task.sleep(for: .milliseconds(700))
            page = try await link.page()
            if page.app == me { throw ActionError("Nabra is still in front") }
        }
        front = page.app
        var elements: [ScreenElement] = []
        backButton = nil
        for item in page.items {
            // The status bar and the Dynamic Island, where Nabra shows its own buttons.
            if item.y < 0.06, page.app == Self.homeScreen { continue }
            let e = ScreenElement(id: elements.count + 1, role: .init(rawValue: item.role) ?? .button, label: item.label, value: item.value,
                                  isSecure: item.secure, center: UnitPoint2D(x: item.x, y: item.y))
            if item.back { backButton = e }
            elements.append(e)
        }
        let text = elements.filter { $0.role == .text || $0.label.count > 70 }.map { $0.label + ($0.value.isEmpty ? "" : " " + $0.value) }
        return ScreenFrame(address: front, title: front == Self.homeScreen ? "Home Screen" : "", elements: elements,
                           text: text.joined(separator: " · "), isLive: true)
    }

    func perform(_ action: AgentAction) async throws -> String? {
        try await link.connect()
        switch action {
        case .tap(let e): return try await tap(e) ? nil : "The screen changed before this step"
        case .type(let e, let text, let submit):
            guard try await tap(e) else { return "The screen changed before this step" }
            try await Task.sleep(for: .milliseconds(500))
            try await link.key("a", ["cmd"])
            try await link.type(text)
            if submit { try await link.key("enter") }
            return nil
        case .scroll(let down):
            let (from, to) = down ? (0.72, 0.30) : (0.30, 0.72)
            // Holding still at the end stops the page where the finger stops.
            try await link.stroke([(0.5, from, 0), (0.5, to, 260), (0.5, to, 340)])
            return nil
        case .back:
            if let b = backButton { return try await tap(b) ? nil : "The screen changed before this step" }
            try await link.key("[", ["cmd"])
            return nil
        case .home: try await link.home(); return nil
        case .openApp(let name):
            if catalog == nil { catalog = AppCatalog(try await link.apps()) }
            guard let app = catalog?.find(name) else { return "There is no app called \(name)" }
            do { try await link.launch(app.id) } catch { return "\(name) could not be opened" }
            return nil
        case .open(let url): try await link.launch("com.apple.mobilesafari", link: url.absoluteString); return nil
        default: return "Not available on the phone"
        }
    }

    /// Looks again first, and touches the control where it is now.
    private func tap(_ e: ScreenElement) async throws -> Bool {
        let expected = front
        let now = try await observe()
        guard now.address == expected, let target = now.same(e) else { return false }
        try await link.stroke([(target.center.x, target.center.y, 0), (target.center.x, target.center.y, 70)])
        return true
    }

    /// Brings Nabra to the front while `think` runs, then returns to the app that was there.
    func inForeground<T: Sendable>(_ think: @Sendable () async throws -> T) async throws -> T {
        if await Self.isActive() { return try await think() }
        let app = front
        try await link.launch(me)
        for _ in 0..<30 where await !Self.isActive() { try await Task.sleep(for: .milliseconds(100)) }
        guard await Self.isActive() else { throw ActionError("Nabra could not come to the front") }
        let result: Result<T, Error>
        do { result = .success(try await think()) } catch { result = .failure(error) }
        if app == Self.homeScreen { try await link.home() } else { try await link.launch(app) }
        try await Task.sleep(for: .milliseconds(500))
        return try result.get()
    }

    @MainActor private static func isActive() -> Bool { UIApplication.shared.applicationState == .active }
}
#endif
