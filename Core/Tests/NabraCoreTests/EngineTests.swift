import XCTest
@testable import NabraCore

actor FakePlanner: Planner {
    private var script: [Decision]
    private(set) var steps: [StepContext] = []
    private var delay: Duration = .zero
    private var hook: (@Sendable (Int) async -> Void)?
    init(_ script: [Decision]) { self.script = script }
    func slow(_ d: Duration) { delay = d }
    func onCall(_ h: @escaping @Sendable (Int) async -> Void) { hook = h }

    func decide(_ step: StepContext) async throws -> Decision {
        steps.append(step)
        await hook?(steps.count)
        try await Task.sleep(for: delay)
        return script.isEmpty ? Decision(.done, say: "تم") : script.removeFirst()
    }
}

actor FakeDriver: ScreenDriver, DeviceServices {
    var done: [String] = []
    var frame: ScreenFrame
    private var hook: (@Sendable () async -> Void)?
    init(_ elements: [ScreenElement]) { frame = ScreenFrame(address: "a", elements: elements) }
    func show(_ f: ScreenFrame) { frame = f }
    func onPerform(_ h: @escaping @Sendable () async -> Void) { hook = h }
    func observe() async throws -> ScreenFrame { frame }
    func perform(_ a: AgentAction) async throws -> String? { done.append(a.summary(.en)); await hook?(); return nil }
    func perform(_ a: AgentAction) async throws -> String { done.append(a.summary(.en)); return "saved" }
}

final class EngineTests: XCTestCase {
    private let page = [
        ScreenElement(id: 1, role: .search, label: "Search"), ScreenElement(id: 2, role: .link, label: "News"),
        ScreenElement(id: 3, role: .button, label: "Send"), ScreenElement(id: 4, role: .button, label: "Pay"),
        ScreenElement(id: 5, role: .link, label: "Sport"),
    ]

    private func engine(_ p: FakePlanner, _ d: FakeDriver, _ mode: ControlMode = .web) -> AgentEngine {
        var l = AgentEngine.Limits()
        l.settleInterval = .milliseconds(1)
        return AgentEngine(planner: p, driver: d, services: d, mode: mode, language: .en, limits: l)
    }

    private func play(_ e: AgentEngine, react: @escaping @Sendable (AgentEvent) async -> Void = { _ in }) async -> [AgentEvent] {
        var log: [AgentEvent] = []
        for await ev in e.events {
            log.append(ev)
            if ev == .state(.idle) { break }
            await react(ev)
        }
        return log
    }

    func testRunsToTheAnswer() async {
        let p = FakePlanner([Decision(.typeAndSubmit, element: 1, text: "weather"), Decision(.tap, element: 2), Decision(.done, say: "Sunny")])
        let d = FakeDriver(page), e = engine(p, d)
        await e.setMemory(["lives in Utrecht"])
        await e.submit("weather")
        let log = await play(e)
        let done = await d.done
        XCTAssertEqual(done, ["Type “weather” in Search", "Tap: News"])
        XCTAssertTrue(log.contains(.say("Sunny")))
        let steps = await p.steps
        XCTAssertEqual(steps[0].memory, ["lives in Utrecht"])
        XCTAssertTrue(steps[2].history.contains("Tap: News"))
    }

    func testApproval() async {
        for (reply, expected) in [("yes", ["Tap: Send"]), ("no", []), ("open sport instead", [])] {
            let p = FakePlanner([Decision(.tap, element: 3)]), d = FakeDriver(page), e = engine(p, d)
            await e.submit("go on")
            _ = await play(e) { if case .state(.waitingForApproval) = $0 { await e.submit(reply) } }
            let done = await d.done
            XCTAssertEqual(done, expected, reply)
        }
    }

    func testApprovalIsVoidWhenScreenChanged() async {
        let p = FakePlanner([Decision(.tap, element: 3)]), d = FakeDriver(page), e = engine(p, d)
        await e.submit("go on")
        _ = await play(e) {
            if case .state(.waitingForApproval) = $0 {
                await d.show(ScreenFrame(address: "b", elements: []))
                await e.submit("yes")
            }
        }
        let done = await d.done
        XCTAssertEqual(done, [])
    }

    func testPaymentIsHandedOverThenContinues() async {
        let p = FakePlanner([Decision(.tap, element: 4)]), d = FakeDriver(page), e = engine(p, d)
        await e.submit("go on")
        let log = await play(e) { if case .state(.waitingForAnswer) = $0 { await e.submit("done") } }
        let done = await d.done
        XCTAssertEqual(done, [])
        XCTAssertTrue(log.contains(.say("تم")))
        let last = await p.steps.last!
        XCTAssertTrue(last.history.last!.contains("by hand"))
    }

    func testCorrectionWhileThinkingDropsTheDecision() async {
        let p = FakePlanner([Decision(.tap, element: 2)]), d = FakeDriver(page), e = engine(p, d)
        await p.onCall { n in if n == 1 { await e.submit("no, sport please") } }
        await e.submit("open news")
        _ = await play(e)
        let done = await d.done
        XCTAssertEqual(done, [])
        let steps = await p.steps
        XCTAssertTrue(steps[1].goal.contains("open news") && steps[1].goal.contains("sport please"))
    }

    func testStopThenNewTask() async {
        let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d)
        await p.slow(.milliseconds(20))
        await p.onCall { n in if n == 1 { await e.submit("stop") } }
        await e.submit("open news")
        _ = await play(e)
        await e.submit("open sport now")
        _ = await play(e)
        let done = await d.done
        XCTAssertEqual(done, [])
        let goal = await p.steps.last!.goal
        XCTAssertEqual(goal, "open sport now")
    }

    func testRepeatingWithoutEffectStops() async {
        let p = FakePlanner(Array(repeating: Decision(.tap, element: 2), count: 9)), d = FakeDriver(page), e = engine(p, d)
        await e.submit("open news")
        let log = await play(e)
        let done = await d.done
        XCTAssertEqual(done, ["Tap: News"])
        XCTAssertTrue(log.contains { if case .failed = $0 { return true } else { return false } })
    }

    func testBadDecisionsAreReportedToTheModel() async {
        let p = FakePlanner([Decision(.tap, element: 99), Decision(.type, element: 2, text: "x"), Decision(.open, text: "javascript:alert(1)")])
        let d = FakeDriver(page), e = engine(p, d)
        await e.submit("go on")
        _ = await play(e)
        let done = await d.done
        XCTAssertEqual(done, [])
        let h = await p.steps.last!.history
        XCTAssertEqual(h.filter { $0.hasPrefix("Failed") }.count, 3)
    }

    func testReminderAndSearch() async {
        let p = FakePlanner([Decision(.search, text: "طقس دمشق"), Decision(.reminder, text: "Milk", date: "2027-01-05T09:00")])
        let d = FakeDriver(page), e = engine(p, d)
        await e.submit("go on")
        _ = await play(e)
        let done = await d.done
        XCTAssertEqual(done, ["Open duckduckgo.com", "Reminder: Milk"])
    }

    // MARK: Whole phone

    func testOpeningAnAppNeedsNoModel() async {
        let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d, .phone)
        await e.submit("open WhatsApp")
        let log = await play(e)
        let done = await d.done, n = await p.steps.count
        XCTAssertEqual(done, ["Open app whatsapp"])
        XCTAssertEqual(n, 0)
        XCTAssertTrue(log.contains(.say("Opened whatsapp.")))
    }

    func testApprovalOnALiveScreenFollowsTheButton() async {
        for (label, expected) in [("Send", ["Tap: Send"]), ("Delete", [])] {
            let button = { ScreenElement(id: 1, role: .button, label: $0) }
            let p = FakePlanner([Decision(.tap, element: 1)]), d = FakeDriver([]), e = engine(p, d, .phone)
            await d.show(ScreenFrame(address: "chat", elements: [button("Send"), ScreenElement(id: 2, role: .text, label: "typing")], isLive: true))
            await e.submit("send it now please")
            _ = await play(e) {
                if case .state(.waitingForApproval) = $0 {
                    await d.show(ScreenFrame(address: "chat", elements: [button(label)], isLive: true))
                    await e.submit("yes")
                }
            }
            let done = await d.done
            XCTAssertEqual(done, expected, label)
        }
    }

    // MARK: Taught tasks

    func testReplayNeedsNoModelUntilTheEnd() async {
        let skill = TaughtSkill(name: "news", steps: [
            TaughtStep(.open, text: "https://a.com/x?id=5"), TaughtStep(.submit, role: .search, label: "search", text: "cats"), TaughtStep(.tap, role: .link, label: "News"),
        ])
        let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d)
        await e.run(skill)
        _ = await play(e)
        let done = await d.done
        XCTAssertEqual(done, ["Open a.com", "Type “cats” in Search", "Tap: News"])
        let n = await p.steps.count
        XCTAssertEqual(n, 1)
    }

    func testReplayHandsOverToTheModelWhenThePageChanged() async {
        let skill = TaughtSkill(name: "news", steps: [TaughtStep(.tap, role: .link, label: "News"), TaughtStep(.tap, role: .link, label: "Gone")])
        let p = FakePlanner([Decision(.tap, element: 5)]), d = FakeDriver(page), e = engine(p, d)
        await e.run(skill)
        _ = await play(e)
        let done = await d.done
        XCTAssertEqual(done, ["Tap: News", "Tap: Sport"])
        let first = await p.steps[0]
        XCTAssertTrue(first.hint.contains("Gone"))
        XCTAssertTrue(first.history.contains { $0.contains("not found") })
    }

    func testReplayStillAsksBeforeSending() async {
        let skill = TaughtSkill(name: "s", steps: [TaughtStep(.tap, role: .button, label: "Send")])
        let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d)
        await e.run(skill)
        _ = await play(e) { if case .state(.waitingForApproval) = $0 { await e.submit("no") } }
        let done = await d.done
        XCTAssertEqual(done, [])
    }

    // MARK: Speed and background

    func testEarlyThinkingIsReusedOnlyForTheSameWords() async throws {
        for (final, calls) in [("open the news", 1), ("open the news about cats", 2)] {
            let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d)
            await e.anticipate("open the news")
            try await Task.sleep(for: .milliseconds(30))
            await e.submit(final)
            _ = await play(e)
            let steps = await p.steps
            XCTAssertEqual(steps.count, calls, final)
            XCTAssertEqual(steps.last!.goal, final)
        }
    }

    func testPauseInBackgroundThenResume() async {
        let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d)
        await p.slow(.milliseconds(30))
        await p.onCall { n in if n == 1 { await e.setPaused(true) } }
        await e.submit("open news")
        let log = await play(e) { if $0 == .state(.paused) { await e.setPaused(false) } }
        XCTAssertTrue(log.contains(.state(.paused)))
        XCTAssertTrue(log.contains(.say("تم")))
        XCTAssertFalse(log.contains { if case .failed = $0 { return true } else { return false } })
    }

    func testStopWhilePaused() async {
        let p = FakePlanner([]), d = FakeDriver(page), e = engine(p, d)
        await e.setPaused(true)
        await e.submit("open news")
        let log = await play(e) { if $0 == .state(.paused) { await e.stop() } }
        XCTAssertEqual(log.last, .state(.idle))
        let n = await p.steps.count
        XCTAssertEqual(n, 0)
    }
}
