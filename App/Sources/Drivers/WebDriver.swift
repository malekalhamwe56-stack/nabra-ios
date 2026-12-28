import NabraCore
import UIKit
import WebKit

/// Eyes and hands inside the app's own browser. No private APIs.
@MainActor
final class WebDriver: NSObject, ScreenDriver {
    let webView: WKWebView
    /// Called for each thing the person does while a lesson is on.
    var onTaught: ((TaughtStep) -> Void)?
    private let script: String

    override init() {
        let dom = Self.resource("dom")
        script = dom + Self.resource("agent")
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let bridge = TeachBridge()
        config.userContentController.add(bridge, contentWorld: .defaultClient, name: "teach")
        config.userContentController.addUserScript(WKUserScript(source: "(() => {\(dom)\(Self.resource("teach"))})()",
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: false,
                                                                in: .defaultClient))
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        super.init()
        bridge.driver = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        open("https://duckduckgo.com")
    }

    private static func resource(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { fatalError("\(name).js is missing") }
        return text
    }

    func open(_ address: String) {
        if let url = URL(string: address) { webView.load(URLRequest(url: url)) }
    }

    func observe() async throws -> ScreenFrame {
        // A new page is not there yet right after a tap.
        for _ in 0..<40 where webView.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        guard let page = try await run("observe") as? [String: Any] else { throw ActionError("The page could not be read") }
        let elements = (page["elements"] as? [[String: Any]] ?? []).compactMap { e -> ScreenElement? in
            guard let id = e["id"] as? Int, let role = (e["role"] as? String).flatMap(ScreenElement.Role.init) else { return nil }
            return ScreenElement(id: id, role: role, label: e["label"] as? String ?? "", value: e["value"] as? String ?? "",
                                 isSecure: e["secure"] as? Bool ?? false,
                                 center: UnitPoint2D(x: e["x"] as? Double ?? 0.5, y: e["y"] as? Double ?? 0.5))
        }
        return ScreenFrame(address: page["address"] as? String ?? "", title: page["title"] as? String ?? "",
                           elements: elements, text: page["text"] as? String ?? "")
    }

    func perform(_ action: AgentAction) async throws -> String? {
        switch action {
        case .tap(let e): return try await run("tap", ["id": e.id, "label": e.label]) as? String
        case .type(let e, let text, let submit):
            return try await run("type", ["id": e.id, "label": e.label, "text": text, "submit": submit]) as? String
        case .scroll(let down): return try await run("scroll", ["down": down]) as? String
        case .back: return webView.goBack() == nil ? "There is no previous page" : nil
        case .open(let url): webView.load(URLRequest(url: url)); return nil
        default: return "Not available in the browser"
        }
    }

    private func run(_ op: String, _ given: [String: Any] = [:]) async throws -> Any? {
        var arguments: [String: Any] = ["op": op, "id": 0, "label": "", "text": "", "submit": false, "down": true]
        arguments.merge(given) { $1 }
        return try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
    }
}

extension WebDriver: WKUIDelegate {
    /// Links that ask for a new window open here, where the agent can see them.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }
}

/// WebKit keeps message handlers alive, so this one only points weakly at the driver.
@MainActor
private final class TeachBridge: NSObject, WKScriptMessageHandler {
    weak var driver: WebDriver?

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let onTaught = driver?.onTaught, let m = message.body as? [String: Any],
              let kind = (m["kind"] as? String).flatMap(TaughtStep.Kind.init),
              let role = (m["role"] as? String).flatMap(ScreenElement.Role.init) else { return }
        onTaught(TaughtStep(kind, role: role, label: m["label"] as? String ?? "", text: m["text"] as? String ?? "",
                            isSecure: m["secure"] as? Bool ?? false))
    }
}
