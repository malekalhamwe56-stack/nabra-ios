#if PHONE_CONTROL
import Foundation
import NabraCore
import UIKit
import Vision

/// Whole-phone control through WebDriverAgent (Appium, Apache-2.0) running on this same iPhone.
/// Developer builds only: Apple does not allow this in the App Store, and a Mac has to start the helper.
actor PhoneDriver: ScreenDriver {
    private static let base = "http://127.0.0.1:8100"
    private var sessionID: String?
    private var size: (width: Double, height: Double)?

    static func isReachable() async -> Bool {
        var request = URLRequest(url: URL(string: base + "/status")!)
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Reads the screen with on-device text recognition: every line of text becomes something that can be pressed.
    func observe() async throws -> ScreenFrame {
        guard let base64 = try await send("GET", "/screenshot")["value"] as? String, let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let image = UIImage(data: data)?.cgImage else { throw ActionError("No screenshot") }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [Locale.Language(identifier: "ar-SA"), Locale.Language(identifier: "en-US")]
        let lines = try await request.perform(on: image)
        let elements = lines.enumerated().compactMap { i, line -> ScreenElement? in
            guard let text = line.topCandidates(1).first?.string else { return nil }
            let box = line.boundingBox.cgRect
            // Recognition can't tell a field from a button, so a tap on it decides.
            return ScreenElement(id: i + 1, role: .field, label: text, center: UnitPoint2D(x: box.midX, y: 1 - box.midY))
        }
        return ScreenFrame(elements: elements)
    }

    func perform(_ action: AgentAction) async throws -> String? {
        switch action {
        case .tap(let e): try await tap(e.center)
        case .type(let e, let text, let submit):
            try await tap(e.center)
            try await command("/wda/keys", ["value": [text + (submit ? "\n" : "")]])
        case .scroll(let down):
            let s = try await screenSize(), d = down ? 0.3 : -0.3
            try await command("/wda/dragfromtoforduration", ["fromX": 0.5 * s.width, "fromY": (0.5 + d) * s.height,
                                                            "toX": 0.5 * s.width, "toY": (0.5 - d) * s.height, "duration": 0.05])
        case .home: _ = try await send("POST", "/wda/homescreen", [:])
        case .openApp(let name):
            guard let id = Self.apps[name.lowercased()] else { return "Unknown app. Go home and look for its icon." }
            try await command("/wda/apps/activate", ["bundleId": id])
        default: return "Not available when controlling the phone"
        }
        return nil
    }

    private static let apps = [
        "settings": "com.apple.Preferences", "messages": "com.apple.MobileSMS", "safari": "com.apple.mobilesafari", "mail": "com.apple.mobilemail",
        "photos": "com.apple.mobileslideshow", "notes": "com.apple.mobilenotes", "maps": "com.apple.Maps", "calendar": "com.apple.mobilecal",
        "music": "com.apple.Music", "app store": "com.apple.AppStore", "clock": "com.apple.mobiletimer", "whatsapp": "net.whatsapp.WhatsApp",
        "youtube": "com.google.ios.youtube", "instagram": "com.burbn.instagram", "telegram": "ph.telegra.Telegraph",
    ]

    private func tap(_ p: UnitPoint2D) async throws {
        let s = try await screenSize()
        try await command("/wda/tap", ["x": p.x * s.width, "y": p.y * s.height])
    }

    private func screenSize() async throws -> (width: Double, height: Double) {
        if let size { return size }
        guard let v = try await send("GET", "/window/size")["value"] as? [String: Any],
              let w = v["width"] as? Double, let h = v["height"] as? Double, w > 0, h > 0 else { throw ActionError("No screen size") }
        size = (w, h)
        return (w, h)
    }

    private func command(_ path: String, _ body: [String: Any]) async throws {
        do { _ = try await send("POST", "/session/\(try await openSession())" + path, body) }
        catch let e as ActionError where e.description.contains("invalid session id") {
            // The helper restarted. The command never ran, so trying again is safe.
            sessionID = nil
            _ = try await send("POST", "/session/\(try await openSession())" + path, body)
        }
    }

    private func openSession() async throws -> String {
        if let sessionID { return sessionID }
        let reply = try await send("POST", "/session", ["capabilities": ["alwaysMatch": [String: Any]()]])
        guard let id = (reply["value"] as? [String: Any])?["sessionId"] as? String ?? reply["sessionId"] as? String else { throw ActionError("No session") }
        sessionID = id
        _ = try await send("POST", "/session/\(id)/appium/settings",
                           ["settings": ["waitForIdleTimeout": 0, "animationCoolOffTimeout": 0, "screenshotQuality": 1]])
        return id
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: Self.base + path)!, timeoutInterval: 20)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        do { (data, _) = try await URLSession.shared.data(for: request) }
        catch let e as URLError where e.code == .cannotConnectToHost { throw ActionError("WebDriverAgent is not running") }
        let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if let v = reply["value"] as? [String: Any], let error = v["error"] as? String { throw ActionError("\(error): \(v["message"] ?? "")") }
        return reply
    }
}
#endif
