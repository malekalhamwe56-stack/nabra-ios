import Foundation

public enum AgentState: Equatable, Sendable {
    case idle, thinking, acting
    /// The local model can't run while the app is in the background.
    case paused
    case waitingForAnswer(String)
    case waitingForApproval(String)
}

public enum AgentEvent: Equatable, Sendable {
    case state(AgentState)
    /// The final answer.
    case say(String)
    /// Questions, approvals and hand-offs.
    case prompt(String)
    /// What is being done, and which step it is.
    case action(String, step: Int)
    case failed(String)
    /// Milliseconds the last decision took.
    case latency(Int)
}

/// See, decide, check, act, look again. An actor, so a spoken interruption can never race a tap.
public actor AgentEngine {
    public struct Limits: Sendable {
        public var maxSteps = 30
        public var settleInterval: Duration = .milliseconds(150)
        public var settleTries = 12
        public init() {}
    }

    public nonisolated let events: AsyncStream<AgentEvent>
    private let emit: AsyncStream<AgentEvent>.Continuation
    private let planner: any Planner
    private let driver: any ScreenDriver
    private let services: any DeviceServices
    private let mode: ControlMode
    private let language: AppLanguage
    private let policy: SafetyPolicy
    private let limits: Limits
    private let now: @Sendable () -> String

    private var memory: [String] = []
    private var history: [String] = []
    private var inbox: [String] = []
    private var running: Task<Void, Never>?
    private var runID = 0
    private var waiter: CheckedContinuation<String?, Never>?
    private var state: AgentState = .idle
    private var deciding: Task<Decision, Error>?
    private var isPaused = false
    private var resumeWaiter: CheckedContinuation<Void, Never>?
    private var early: (goal: String, task: Task<(ScreenFrame, Decision), Error>)?

    public init(planner: any Planner, driver: any ScreenDriver, services: any DeviceServices, mode: ControlMode,
                language: AppLanguage, limits: Limits = Limits(),
                now: @escaping @Sendable () -> String = {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX")
                    f.dateFormat = "EEEE yyyy-MM-dd'T'HH:mmxxx"
                    return f.string(from: Date())
                }) {
        self.planner = planner
        self.driver = driver
        self.services = services
        self.mode = mode
        self.language = language
        self.limits = limits
        self.now = now
        policy = SafetyPolicy(language: language)
        (events, emit) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    // MARK: Input

    public func setMemory(_ facts: [String]) { memory = facts }

    /// Starts thinking while the person is still finishing the sentence. Nothing is touched until `submit` confirms it.
    public func anticipate(_ text: String) {
        let goal = Self.trim(text)
        guard running == nil, waiter == nil, !isPaused, goal.split(separator: " ").count >= 2, early?.goal != goal else { return }
        early?.task.cancel()
        let history = history + ["User: \(goal)"], memory = memory, planner = planner, driver = driver, mode = mode, language = language, now = now()
        early = (goal, Task {
            let frame = try await driver.observe()
            let step = StepContext(goal: goal, now: now, mode: mode, language: language, memory: memory,
                                   history: Self.recent(history), hint: "", frame: frame)
            return (frame, try await planner.decide(step))
        })
    }

    /// Anything the person said or typed. Works at any moment, including in the middle of a task.
    public func submit(_ text: String) {
        let t = Self.trim(text)
        guard !t.isEmpty else { return }
        if VoiceCommand.parse(t) == .stop { return stop() }
        if let w = waiter {
            waiter = nil
            return w.resume(returning: t)
        }
        inbox.append(t)
        if early?.goal != t { dropEarly() }
        start(skill: nil)
    }

    /// Repeats a taught task. Fast and exact while the page still looks the same; the model takes over when it doesn't.
    public func run(_ skill: TaughtSkill) {
        stop()
        inbox = [skill.name]
        start(skill: skill)
    }

    public func stop() {
        running?.cancel()
        running = nil
        deciding?.cancel()
        dropEarly()
        runID += 1
        inbox = []
        if let w = waiter { waiter = nil; w.resume(returning: nil) }
        if let r = resumeWaiter { resumeWaiter = nil; r.resume() }
        set(.idle)
    }

    public func newConversation() {
        stop()
        history = []
    }

    /// Call with true before the app leaves the foreground when the brain uses the GPU.
    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            deciding?.cancel()
            dropEarly()
        } else if let r = resumeWaiter {
            resumeWaiter = nil
            r.resume()
        }
    }

    // MARK: Loop

    private func start(skill: TaughtSkill?) {
        guard running == nil else { return }
        runID += 1
        let id = runID
        running = Task { await self.loop(id, skill) }
    }

    private func loop(_ id: Int, _ skill: TaughtSkill?) async {
        do {
            var goal = "", hint = "", step = 0
            var lastTry: (action: AgentAction, frame: ScreenFrame)?, repeats = 0
            while true {
                try check(id)
                if !inbox.isEmpty {
                    let said = inbox.joined(separator: ". ")
                    inbox = []
                    // A correction in the middle of a task adds to the goal instead of replacing it.
                    goal = goal.isEmpty ? said : "\(goal). User then said: \(said)"
                    note("User: \(said)")
                    if skill == nil, mode == .phone, step == 0, let done = try await quick(said, id) {
                        note("You said: \(done)")
                        emit.yield(.say(done))
                        return finish(id)
                    }
                    if let skill, step == 0 {
                        step = try await replay(skill, id)
                        hint = skill.hint
                        if step >= skill.steps.count, inbox.isEmpty { note("All taught steps were repeated") }
                        if !inbox.isEmpty { continue }
                    }
                }
                guard step < limits.maxSteps else { throw ActionError(language.pick("وصلت للحد الأقصى من الخطوات.", "I reached the step limit.")) }
                step += 1

                let (frame, decision) = try await next(goal, hint, id)
                try check(id)
                // They spoke while the model was thinking: this decision is out of date.
                guard inbox.isEmpty else { continue }

                switch decision.kind {
                case .done:
                    let answer = Self.trim(decision.say)
                    note("You said: \(answer)")
                    emit.yield(.say(answer.isEmpty ? language.pick("خلصت.", "Done.") : answer))
                    return finish(id)
                case .ask:
                    let q = Self.trim(decision.say.isEmpty ? decision.text : decision.say)
                    guard !q.isEmpty else { note("Your question was empty. Choose another step."); continue }
                    note("You asked: \(q)")
                    let answer = try await ask(q, .waitingForAnswer(q), id)
                    note("User answered: \(answer)")
                    goal += ". User answered: \(answer)"
                    continue
                default: break
                }

                do {
                    let action = try resolve(decision, frame)
                    if let l = lastTry, l.action == action, l.frame.looksLike(frame), action != .wait {
                        repeats += 1
                        guard repeats < 3 else { throw Stuck() }
                        note("\(action.summary(.en)) changed nothing. Do something different.")
                        continue
                    }
                    repeats = 0
                    lastTry = (action, frame)
                    let result = try await perform(action, frame, goal: goal, step: step, id)
                    note("\(action.summary(.en))\(result.map { " → \($0)" } ?? "")")
                } catch let e as ActionError {
                    note("Failed: \(e.description)")
                }
            }
        } catch {
            guard id == runID else { return }
            if error is Stuck {
                emit.yield(.failed(language.pick("علقت بنفس الخطوة. جرّب تقلي بطريقة تانية، أو علّمني المهمة.",
                                                 "I'm stuck on the same step. Try saying it differently, or teach me the task.")))
            } else if !(error is CancellationError) {
                emit.yield(.failed(String(describing: error)))
            }
            finish(id)
        }
    }

    private struct Stuck: Error {}

    private func finish(_ id: Int) {
        guard id == runID else { return }
        running = nil
        set(.idle)
        // Something said in the very last moment starts a new run.
        if !inbox.isEmpty { start(skill: nil) }
    }

    /// One look and one decision, reusing the early guess when it was for exactly these words and this screen.
    private func next(_ goal: String, _ hint: String, _ id: Int) async throws -> (ScreenFrame, Decision) {
        set(.thinking)
        let began = ContinuousClock.now
        let guess = early
        early = nil
        let frame = try await settled()
        if let guess {
            if guess.goal == goal, hint.isEmpty, let (seen, decision) = try? await guess.task.value, seen.looksLike(frame) {
                report(began)
                return (frame, decision)
            }
            guess.task.cancel()
        }
        let step = StepContext(goal: goal, now: now(), mode: mode, language: language, memory: memory,
                               history: Self.recent(history), hint: hint, frame: frame)
        while true {
            try check(id)
            if isPaused {
                set(.paused)
                await withCheckedContinuation { resumeWaiter = $0 }
                try check(id)
                set(.thinking)
            }
            let planner = planner
            let task = Task { try await planner.decide(step) }
            deciding = task
            do {
                let decision = try await task.value
                deciding = nil
                report(began)
                return (frame, decision)
            } catch {
                deciding = nil
                // Leaving the app cancels the model. That is a pause and not a failure.
                if isPaused { continue }
                throw error
            }
        }
    }

    private func report(_ began: ContinuousClock.Instant) {
        let d = began.duration(to: .now).components
        emit.yield(.latency(Int(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000)))
    }

    /// "Open WhatsApp" needs no thinking. Nil hands the request to the model.
    private func quick(_ said: String, _ id: Int) async throws -> String? {
        guard let command = QuickCommand.parse(said) else { return nil }
        let action: AgentAction
        switch command {
        case .open(let name): action = .openApp(name)
        case .home: action = .home
        case .back: action = .back
        case .scroll(let down): action = .scroll(down: down)
        }
        set(.acting)
        let problem = try await driver.perform(action)
        try check(id)
        guard problem == nil else { return nil }
        emit.yield(.action(action.summary(language), step: 1))
        if case .open(let name) = command { return language.pick("فتحت \(name).", "Opened \(name).") }
        return language.pick("تم.", "Done.")
    }

    // MARK: Taught tasks

    /// Returns how many steps were repeated. Stops quietly at the first one that no longer fits.
    private func replay(_ skill: TaughtSkill, _ id: Int) async throws -> Int {
        for (i, step) in skill.steps.enumerated() {
            let action: AgentAction
            var frame = ScreenFrame(elements: [])
            if step.kind == .open {
                guard let url = Self.webURL(step.text) else { return i }
                action = .open(url)
            } else {
                frame = try await settled()
                try check(id)
                guard let e = ElementMatcher.find(step, in: frame) else {
                    note("Taught step not found: \(step.line)")
                    return i
                }
                action = step.kind == .tap ? .tap(e) : .type(e, text: step.text, submit: step.kind == .submit)
            }
            guard inbox.isEmpty else { return i }
            do {
                // The person opened this exact address while teaching, so it counts as given by them.
                _ = try await perform(action, frame, goal: step.text, step: i + 1, id)
                note(action.summary(.en))
            } catch let e as ActionError {
                note("Taught step failed: \(step.line). \(e.description)")
                return i
            }
        }
        return skill.steps.count
    }

    // MARK: Acting

    private func resolve(_ d: Decision, _ frame: ScreenFrame) throws -> AgentAction {
        func element() throws -> ScreenElement {
            guard let e = frame.element(d.element) else { throw ActionError("There is no control [\(d.element)]") }
            return e
        }
        func text() throws -> String {
            let t = Self.trim(d.text)
            guard !t.isEmpty else { throw ActionError("text is empty") }
            return t
        }
        guard Decision.Kind.allowed(in: mode).contains(d.kind) else { throw ActionError("\(d.kind.rawValue) is not available here") }
        switch d.kind {
        case .tap: return .tap(try element())
        case .type, .typeAndSubmit:
            let e = try element()
            guard e.role.isEditable else { throw ActionError("[\(e.id)] is a \(e.role.rawValue), not a field") }
            return .type(e, text: try text(), submit: d.kind == .typeAndSubmit)
        case .scrollDown: return .scroll(down: true)
        case .scrollUp: return .scroll(down: false)
        case .back: return .back
        case .home: return .home
        case .wait: return .wait
        case .search:
            var c = URLComponents(string: "https://duckduckgo.com/")!
            c.queryItems = [URLQueryItem(name: "q", value: try text())]
            return .open(c.url!)
        case .open:
            let t = try text()
            if mode == .phone, Self.webURL(t) == nil { return .openApp(t) }
            guard let u = Self.webURL(t) ?? Self.webURL("https://" + t) else { throw ActionError("Not an https address") }
            return .open(u)
        case .reminder:
            guard d.date.isEmpty || Self.date(d.date) != nil else { throw ActionError("date is not ISO 8601") }
            return .reminder(title: try text(), due: Self.date(d.date))
        case .event:
            guard let start = Self.date(d.date) else { throw ActionError("date is not ISO 8601") }
            return .event(title: try text(), start: start, end: start.addingTimeInterval(3600))
        case .ask, .done: throw ActionError("Not an action")
        }
    }

    private func perform(_ action: AgentAction, _ frame: ScreenFrame, goal: String, step: Int, _ id: Int) async throws -> String? {
        set(.acting)
        // The engine builds search addresses itself, so their query is expected.
        var isSearch = false
        if case .open(let u) = action { isSearch = u.host == "duckduckgo.com" }
        switch isSearch ? .allow : policy.review(action, goal: goal) {
        case .allow: break
        case .handOff(let why):
            emit.yield(.prompt(why))
            // Wait for the person to do it, then continue from whatever the screen shows.
            let reply = try await ask(language.pick("قلي «تم» لما تخلص.", "Say “done” when you're finished."), .waitingForAnswer(why), id)
            if VoiceCommand.parse(reply) == .no { throw ActionError("The user does not want this step.") }
            return "The user did this step by hand"
        case .confirm(let question):
            switch VoiceCommand.parse(try await ask(question, .waitingForApproval(question), id)) {
            case .yes: break
            case .instruction(let other):
                inbox.insert(other, at: 0)
                throw ActionError("Not approved. The user said something else.")
            default: throw ActionError("The user said no. Do not try this step again.")
            }
            // Approval was for the screen the person saw.
            set(.acting)
            if !frame.elements.isEmpty {
                let current = try await driver.observe()
                try check(id)
                guard Self.stillFits(action, frame, current) else { throw ActionError("The screen changed while waiting for approval. Look again.") }
            }
        }
        try check(id)
        emit.yield(.action(action.summary(language), step: step))
        if case .wait = action { try await Task.sleep(for: .seconds(1)); return nil }
        return action.touchesScreen ? try await driver.perform(action) : try await services.perform(action)
    }

    private static func stillFits(_ action: AgentAction, _ seen: ScreenFrame, _ now: ScreenFrame) -> Bool {
        guard seen.isLive else { return now.looksLike(seen) }
        guard now.address == seen.address else { return false }
        switch action {
        case .tap(let e), .type(let e, _, _): return now.same(e) != nil
        default: return true
        }
    }

    private func ask(_ question: String, _ s: AgentState, _ id: Int) async throws -> String {
        // Something said just before the question is a new instruction, never the answer to it.
        guard inbox.isEmpty else { throw ActionError("The user gave a new instruction.") }
        try check(id)
        set(s)
        emit.yield(.prompt(question))
        let answer = await withCheckedContinuation { waiter = $0 }
        try check(id)
        guard let answer else { throw CancellationError() }
        return answer
    }

    // MARK: Helpers

    /// Looks until two frames in a row match, instead of sleeping for a fixed time.
    private func settled() async throws -> ScreenFrame {
        var frame = try await driver.observe()
        for _ in 0..<limits.settleTries {
            try await Task.sleep(for: limits.settleInterval)
            let next = try await driver.observe()
            if next.looksLike(frame) { return next }
            frame = next
        }
        return frame
    }

    private func dropEarly() { early?.task.cancel(); early = nil }

    private func note(_ line: String) {
        history.append(StepContext.clean(line, 220))
        if history.count > 40 { history.removeFirst(20) }
    }

    private static func recent(_ h: [String]) -> [String] { Array(h.suffix(10)) }

    private func check(_ id: Int) throws { if id != runID || Task.isCancelled { throw CancellationError() } }

    private func set(_ s: AgentState) {
        guard s != state else { return }
        state = s
        emit.yield(.state(s))
    }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// https only: no javascript:, file: or custom schemes that could leave the browser.
    static func webURL(_ s: String) -> URL? {
        guard let u = URL(string: s), u.scheme?.lowercased() == "https", let h = u.host, h.contains(".") else { return nil }
        return u
    }

    static func date(_ s: String) -> Date? {
        if let d = ISO8601DateFormatter().date(from: s) { return d }
        // Small models often leave out seconds or the offset. Then local time is what the person meant.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for p in ["yyyy-MM-dd'T'HH:mmxxx", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            f.dateFormat = p
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
