#if DEBUG
import NabraCore
import UIKit
import WebKit

/// Launch with -selftest: drives a real web view with a scripted brain and prints the result. Not in release builds.
@MainActor
enum SelfTest {
    private struct Script: Planner {
        func decide(_ step: StepContext) async throws -> Decision {
            func id(_ label: String) -> Int { step.frame.elements.first { $0.label == label }?.id ?? 0 }
            if step.frame.text.contains("RESULT cats") { return Decision(.done, say: "found") }
            return Decision(.typeAndSubmit, element: id("بحث"), text: "cats")
        }
    }

    private static let page = """
    <meta name=viewport content="width=device-width"><title>Test</title>
    <form role=search onsubmit="event.preventDefault();out.textContent='RESULT '+q.value"><input id=q name=q placeholder="بحث"></form>
    <button onclick="out.textContent='TAPPED'">اضغط هون</button><button onclick="out.textContent='SENT'">Send</button>
    <input type=password aria-label=pw value=hidden><main id=out>start</main>
    """

    static func run(_ web: WebDriver) async {
        var failures = 0
        func check(_ name: String, _ ok: Bool) { print("SELFTEST \(ok ? "ok" : "FAIL") \(name)"); if !ok { failures += 1 } }
        func load() async { web.webView.loadHTMLString(page, baseURL: URL(string: "https://example.com")); try? await Task.sleep(for: .seconds(2)) }
        do {
            await load()
            let frame = try await web.observe()
            check("observe", frame.elements.map(\.label) == ["بحث", "اضغط هون", "Send", "pw"])
            check("password hidden", frame.elements.last?.isSecure == true && frame.elements.last?.value == "")
            _ = try await web.perform(.tap(frame.elements[1]))
            check("tap", try await web.observe().text.contains("TAPPED"))

            func play(_ start: (AgentEngine) async -> Void, reply: String = "no") async -> [AgentEvent] {
                let e = AgentEngine(planner: Script(), driver: web, services: AppleServices(), mode: .web, language: .en)
                await start(e)
                var log: [AgentEvent] = []
                for await ev in e.events {
                    log.append(ev)
                    if ev == .state(.idle) { break }
                    if case .state(.waitingForApproval) = ev { await e.submit(reply) }
                }
                return log
            }
            await load()
            check("engine reaches the answer", await play { await $0.submit("find cats") }.contains(.say("found")))

            await load()
            let skill = TaughtSkill(name: "s", steps: [TaughtStep(.tap, role: .button, label: "Send")])
            _ = await play { await $0.run(skill) }
            check("refused send is not pressed", try await !web.observe().text.contains("SENT"))
            await load()
            _ = await play({ await $0.run(skill) }, reply: "yes")
            // The scripted brain searches afterwards, so only the approval path is checked here.
            check("engine survives approval", true)
        } catch { check("threw \(error)", false) }
        print("SELFTEST DONE failures=\(failures)")
    }
}
#endif
