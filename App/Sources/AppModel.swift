import MLXFoundationModels
import NabraCore
import Observation
import SwiftUI

struct FeedItem: Identifiable, Equatable {
    enum Kind { case user, agent, action, error }
    let id = UUID()
    let kind: Kind
    var text: String
}

/// Connects voice, brain, engine and screen. The only place that knows about all of them.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var state: AgentState = .idle
    private(set) var feed: [FeedItem] = []
    private(set) var partial = ""
    private(set) var level: Float = 0
    private(set) var isListening = false
    private(set) var latency: Int?
    private(set) var statuses: [Brain: Brain.Status] = [:]
    /// Not nil while the person is showing a task.
    private(set) var lesson: SkillRecorder?
    private(set) var saved = Saved.load()

    var language: AppLanguage { didSet { keep(language.rawValue, "language"); stopListening(); rebuild(); syncTasks() } }
    /// Nil picks the strongest one that is ready.
    var preferred: Brain? { didSet { keep(preferred?.rawValue, "brain"); rebuild() } }
    var mode: ControlMode { didSet { keep(mode.rawValue, "mode"); rebuild() } }
    var speaks: Bool { didSet { keep(speaks, "speaks"); if !speaks { voice.silence() } } }

    /// Connecting to the phone's own services: only on a real iPhone.
    enum PhoneStatus: Equatable { case off, connecting, ready, failed(String) }
    private(set) var phoneStatus = PhoneStatus.off
    let pairing = PhonePairing()
    let web = WebDriver()
    #if !targetEnvironment(simulator)
    @ObservationIgnored private let phone = PhoneLink()
    #endif
    @ObservationIgnored private let awake = StayAwake()
    @ObservationIgnored private var idleTimer: Task<Void, Never>?
    @ObservationIgnored private let voice = VoiceIO()
    @ObservationIgnored private let services = AppleServices()
    @ObservationIgnored private let live = LiveTask()
    @ObservationIgnored private var engine: AgentEngine?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var waitingToRun: String?

    private init() {
        let d = UserDefaults.standard
        language = d.string(forKey: "language").flatMap(AppLanguage.init)
            ?? (Locale.preferredLanguages.first?.hasPrefix("ar") == true ? .ar : .en)
        preferred = d.string(forKey: "brain").flatMap(Brain.init)
        speaks = d.object(forKey: "speaks") as? Bool ?? true
        mode = d.string(forKey: "mode").flatMap(ControlMode.init) ?? .phone

        voice.onPartial = { [weak self] in self?.heardPartial($0) }
        voice.onEarly = { [weak self] in self?.heardEarly($0) }
        voice.onUtterance = { [weak self] in self?.heard($0, maybeEcho: $1) }
        voice.onLevel = { [weak self] in self?.level = $0 }
        voice.onFailure = { [weak self] in self?.isListening = false; self?.add(.error, $0) }
        StopBridge.stop = { [weak self] in self?.stop() }
        Scheduler.shared.onRun = { [weak self] id in self?.runTask(id) }
        AnswerBridge.answer = { [weak self] yes in
            guard let self, self.isAwaitingApproval else { return }
            self.send(yes ? self.t("نعم", "Yes") : self.t("لا", "No"))
        }
        LiveTask.clearLeftovers()
        Task { await refresh() }
    }

    func t(_ ar: String, _ en: String) -> String { language.pick(ar, en) }

    // MARK: Brain

    /// Strongest first. Everything after the first is a fallback.
    var ready: [Brain] {
        let all = Brain.ranked.filter { statuses[$0] == .ready }
        guard let preferred, all.contains(preferred) else { return all }
        return [preferred] + all.filter { $0 != preferred }
    }

    func refresh() async {
        let before = ready
        for b in Brain.allCases { statuses[b] = await b.status() }
        if engine == nil || ready != before { rebuild() }
    }

    func download(_ brain: Brain) {
        guard let model = brain.localModel, statuses[brain] != .downloading else { return }
        statuses[brain] = .downloading
        // A locked screen would stop a download of this size.
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do { _ = try await model.loadContainer() } catch {
                add(.error, t("ما كمل التنزيل. تأكد من الواي فاي والمساحة وجرّب مرة تانية.", "The download didn't finish. Check Wi-Fi and storage, then try again."))
            }
            UIApplication.shared.isIdleTimerDisabled = false
            await refresh()
        }
    }

    func progress(_ brain: Brain) -> Double? {
        brain.localModel.flatMap { MLXDownloadProgress.shared.download(forModelID: $0.modelID)?.fractionCompleted }
    }

    private func rebuild() {
        listener?.cancel()
        let old = engine
        Task { await old?.stop() }
        state = .idle
        engine = nil
        // Opening apps and going home need no model, so whole-phone control starts without one.
        guard !ready.isEmpty || mode == .phone else { return }
        var driver: any ScreenDriver = web
        var planner = BrainPlanner(brains: ready)
        #if !targetEnvironment(simulator)
        if mode == .phone {
            let phoneDriver = PhoneDriver(link: phone)
            driver = phoneDriver
            planner.inForeground = { try await phoneDriver.inForeground($0) }
        }
        #endif
        let engine = AgentEngine(planner: planner, driver: driver, services: services, mode: mode, language: language)
        self.engine = engine
        listener = Task { [weak self] in
            for await event in engine.events {
                guard !Task.isCancelled else { return }
                self?.handle(event)
            }
        }
        if let model = ready.first?.localModel { Task.detached { _ = try? await model.loadContainer() } }
        if let text = waitingToRun { waitingToRun = nil; send(text) }
    }

    /// The GPU is off limits in the background, so a downloaded model waits until the app is back.
    func sceneChanged(isActive: Bool) {
        let usesGPU = ready.first?.usesGPU == true && mode == .web
        Task { await engine?.setPaused(!isActive && usesGPU) }
        if isActive { Task { await refresh() } }
    }

    // MARK: Talking

    func toggleListening() { if isListening { stopListening() } else { startListening() } }

    func startListening() {
        guard !isListening else { return }
        isListening = true
        Task {
            do { try await voice.start(language: language) } catch {
                isListening = false
                add(.error, "\(error)")
            }
        }
    }

    func stopListening() {
        voice.stop()
        isListening = false
        partial = ""
    }

    private var isAwaitingApproval: Bool { if case .waitingForApproval = state { return true } else { return false } }
    private var isBusy: Bool { state != .idle }

    private func heardPartial(_ text: String) {
        partial = text
        // Two real words are enough to interrupt. One could be a cough or leftover echo.
        if voice.isSpeaking, !isAwaitingApproval, text.split(separator: " ").count >= 2 { voice.silence() }
    }

    private func heardEarly(_ text: String) {
        // Guessing costs nothing on the phone. The cloud allowance is limited, so it isn't spent on guesses.
        guard !isBusy, mode == .web, ready.first != .appleCloud, !voice.isSpeaking, LocalRequest.parse(text) == nil, skill(named: text) == nil else { return }
        Task { await engine?.anticipate(text) }
    }

    private func heard(_ text: String, maybeEcho: Bool) {
        partial = ""
        // While the app reads an approval question aloud, its own echo must never count as "yes".
        if isAwaitingApproval, maybeEcho, VoiceCommand.parse(text) == .yes { return }
        send(text)
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        voice.silence()
        add(.user, text)
        if !isBusy {
            if let local = LocalRequest.parse(text) { return handle(local) }
            if let skill = skill(named: text) { return run(skill) }
        }
        guard let engine else {
            waitingToRun = text
            return add(.error, t("نزّل النموذج المجاني من الإعدادات أول مرة.", "Download the free model in Settings first."))
        }
        let isNew = !isBusy && VoiceCommand.parse(text) != .stop
        if isNew, mode == .phone {
            guard pairing.isPaired else { return add(.error, t("اقرن نبرة بالآيفون أول مرة من البطاقة فوق.", "Pair Nabra with your iPhone first, using the card above.")) }
            idleTimer?.cancel()
            // The work happens in other apps, so the ears have to be open before Nabra leaves the front.
            awake.start()
            startListening()
        }
        if isNew { live.start(goal: text, status: t("عم فكّر", "Thinking"), labels: labels) }
        let facts = saved.memory.relevant(to: text)
        Task {
            if isNew { await engine.setMemory(facts) }
            await engine.submit(text)
        }
    }

    func stop() {
        voice.silence()
        live.end(.failed, t("توقفت", "Stopped"))
        Task { await engine?.stop() }
    }

    func newConversation() {
        voice.silence()
        feed = []
        live.end(.failed, t("توقفت", "Stopped"))
        Task { await engine?.newConversation() }
    }

    // MARK: Memory

    private func handle(_ request: LocalRequest) {
        switch request {
        case .remember(let fact):
            do {
                try saved.memory.remember(fact)
                saved.save()
                reply(t("حفظتها على جهازك.", "Saved on your iPhone."))
            } catch {
                reply(t("ما بحفظ كلمات سر أو أرقام حسابات.", "I don't keep passwords or account numbers."))
            }
        case .forget(let words):
            let gone = saved.memory.forget(words)
            saved.save()
            reply(gone.isEmpty ? t("ما لقيت شي هيك بذاكرتي.", "I have nothing like that saved.") : t("نسيتها: ", "Forgotten: ") + gone.joined(separator: t("، ", ", ")))
        case .schedule(let task):
            addTask(task)
            reply(t("تمام، \(task.describe(.ar)). بيوصلك إشعار، وبضغطة بتشتغل.", "Done, \(task.describe(.en)). You'll get a notification; tap it to run."))
        }
    }

    func editMemory(_ change: (inout Memory) -> Void) { change(&saved.memory); saved.save() }

    // MARK: Schedule

    func addTask(_ task: ScheduledTask) {
        saved.tasks.append(task)
        saved.save()
        Task {
            if await !Scheduler.shared.allow() { add(.error, t("اسمح بالإشعارات من الإعدادات لتشتغل المهام المجدولة.", "Allow notifications in Settings so scheduled tasks can remind you.")) }
            syncTasks()
        }
    }

    func editTasks(_ change: (inout [ScheduledTask]) -> Void) { change(&saved.tasks); saved.save(); syncTasks() }
    private func syncTasks() { Scheduler.shared.sync(saved.tasks, language: language) }

    private func runTask(_ id: UUID) {
        guard let task = saved.tasks.first(where: { $0.id == id }) else { return }
        // Right after launch the brain may still be loading.
        if engine == nil { waitingToRun = task.instruction } else { send(task.instruction) }
    }

    // MARK: Whole phone

    /// Connects with Nabra in front, because the first time iOS asks to allow the local VPN.
    func connectPhone() {
        #if !targetEnvironment(simulator)
        guard phoneStatus != .connecting else { return }
        phoneStatus = .connecting
        Task {
            do {
                try await phone.connect()
                _ = try await phone.apps()
                phoneStatus = .ready
            } catch {
                phone.disconnect()
                phoneStatus = .failed(explain("\(error)"))
            }
        }
        #endif
    }

    func forgetPhone() {
        #if !targetEnvironment(simulator)
        phone.disconnect()
        #endif
        phoneStatus = .off
        pairing.forget()
    }

    /// The local VPN blocks any other VPN, so it doesn't stay on for longer than it is useful.
    private func sleepLater() {
        guard mode == .phone else { return }
        idleTimer?.cancel()
        idleTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled, let self, !self.isBusy else { return }
            #if !targetEnvironment(simulator)
            self.phone.disconnect()
            #endif
            self.phoneStatus = .off
        }
    }

    private func explain(_ raw: String) -> String {
        if raw.contains("pair verify") || raw.contains("pairing file") || raw.contains("not paired") {
            return t("الاقتران ما عاد شغال. اقرن نبرة من جديد من الإعدادات.", "The pairing no longer works. Pair Nabra again in Settings.")
        }
        if raw.contains("disk image") || raw.contains("image mounter") {
            return t("الآيفون ما قبل ملفات المطوّر من آبل. تأكد من الإنترنت وجرّب مرة تانية. التفاصيل: ", "The iPhone didn't load Apple's developer files. Check the internet and try again. Details: ") + raw.prefix(160)
        }
        if raw.contains("VPN") { return t("لازم توافق على الـ VPN المحلي ليقدر نبرة يوصل للهاتف.", "Allow the local VPN so Nabra can reach the phone.") }
        if raw.contains("pairing service") || raw.contains("timed out") || raw.contains("rsd") || raw.contains("tunnel") {
            return t("ما قدرت أوصل لخدمات الهاتف. تأكد إنو وضع المطوّر والواي فاي شغالين. التفاصيل: ", "I couldn't reach the phone's services. Check that Developer Mode and Wi-Fi are on. Details: ") + raw.prefix(160)
        }
        return raw
    }

    // MARK: Teaching

    func startLesson() {
        stop()
        mode = .web
        lesson = SkillRecorder(startingAt: web.webView.url?.absoluteString ?? "")
        web.onTaught = { [weak self] in self?.lesson?.add($0) }
    }

    func openAddress(_ typed: String) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var address = t
        if !t.contains("://") {
            if t.contains("."), !t.contains(" ") { address = "https://" + t } else {
                var c = URLComponents(string: "https://duckduckgo.com/")!
                c.queryItems = [URLQueryItem(name: "q", value: t)]
                address = c.url!.absoluteString
            }
        }
        lesson?.add(TaughtStep(.open, text: address))
        web.open(address)
    }

    func finishLesson(name: String?) {
        let steps = lesson?.finished() ?? []
        lesson = nil
        web.onTaught = nil
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !steps.isEmpty else { return }
        saved.skills.removeAll { $0.matches(name) }
        saved.skills.append(TaughtSkill(name: name, steps: steps))
        saved.save()
        reply(t("تعلمتها. قول «\(name)» وبعملها.", "Learned. Say “\(name)” and I'll do it."))
    }

    func removeSkills(at offsets: IndexSet) { saved.skills.remove(atOffsets: offsets); saved.save() }
    private func skill(named text: String) -> TaughtSkill? { saved.skills.first { $0.matches(text) } }

    func run(_ skill: TaughtSkill) {
        // Tasks are taught in the browser, so they are repeated there.
        if mode != .web { mode = .web }
        guard let engine else { return add(.error, t("نزّل النموذج المجاني من الإعدادات أول مرة.", "Download the free model in Settings first.")) }
        live.start(goal: skill.name, status: t("عم نفّذ", "Working"), labels: labels)
        Task { await engine.run(skill) }
    }

    // MARK: Events

    private func handle(_ event: AgentEvent) {
        switch event {
        case .state(let s):
            state = s
            switch s {
            case .idle:
                awake.stop()
                sleepLater()
            case .thinking: live.update { $0.phase = .thinking; $0.status = t("عم فكّر", "Thinking") }
            case .acting: live.update { $0.phase = .acting; $0.status = t("عم نفّذ", "Working") }
            case .paused: live.update { $0.phase = .paused; $0.detail = t("ارجع للتطبيق لأكمل", "Open the app to continue") }
            case .waitingForAnswer(let q): live.update { $0.phase = .waiting; $0.detail = q }
            case .waitingForApproval(let q): live.update { $0.phase = .approval; $0.detail = q }
            }
        case .say(let text):
            reply(text)
            live.end(.done, text)
        case .prompt(let text): reply(text)
        case .action(let text, let step):
            add(.action, text)
            live.update { $0.detail = text; $0.step = step }
        case .failed(let raw):
            let text = explain(raw)
            add(.error, text)
            live.end(.failed, text)
        case .latency(let ms): latency = ms
        }
    }

    private var labels: LiveTask.Labels { .init(stop: t("وقف", "Stop"), yes: t("موافق", "Go ahead"), no: t("لا", "No")) }

    private func reply(_ text: String) {
        add(.agent, text)
        if speaks, isListening { voice.speak(text) }
    }

    private func add(_ kind: FeedItem.Kind, _ text: String) {
        feed.append(FeedItem(kind: kind, text: text))
        if feed.count > 200 { feed.removeFirst(50) }
    }

    private func keep(_ value: Any?, _ key: String) { UserDefaults.standard.set(value, forKey: key) }
}
