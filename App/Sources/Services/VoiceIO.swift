import AVFoundation
import NabraCore
import Speech

/// Continuous listening and speaking with echo cancellation, so the person can talk over the app.
@MainActor
final class VoiceIO: NSObject {
    /// Live words while the person is still talking.
    var onPartial: (String) -> Void = { _ in }
    /// The words so far, after a very short pause: early enough to start thinking.
    var onEarly: (String) -> Void = { _ in }
    /// A complete utterance, and whether it began while the app itself was talking (so it may be echo).
    var onUtterance: (String, Bool) -> Void = { _, _ in }
    /// Microphone loudness, 0...1.
    var onLevel: (Float) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    /// The assistant has finished talking.
    var onQuiet: () -> Void = {}
    /// In standby: whether the ears are open. A phone call closes them for a while.
    var onStandby: (Bool) -> Void = { _ in }

    /// How long a pause ends an utterance. Lower feels faster but cuts slow speakers off.
    private let pause: Duration = .milliseconds(800)
    private let earlyPause: Duration = .milliseconds(300)
    private let engine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private let feed = AudioFeed()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var pauseTimer: Task<Void, Never>?
    private var heard = ""
    private var overlapped = false
    private var generation = 0
    private var failures = 0
    private var queued = 0
    private var language = AppLanguage.ar
    private(set) var isListening = false
    /// Waiting to be called, for hours and mostly in the background. Then nothing may leave the phone, other apps keep their
    /// full sound, and an interruption is something to come back from.
    private var isStandby = false
    private var name = ""
    private var keeper: Task<Void, Never>?
    private var code: String { language.pick("ar-SA", "en-US") }
    var isSpeaking: Bool { queued > 0 || synthesizer.isSpeaking }

    override init() {
        super.init()
        synthesizer.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
                                               name: AVAudioSession.interruptionNotification, object: nil)
        // Plugging in headphones stops the engine.
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .AVAudioEngineConfigurationChange, object: engine)
    }

    // MARK: Listening

    /// `standbyFor` is the name to listen for. Nil is a normal conversation.
    func start(language: AppLanguage, standbyFor name: String? = nil) async throws {
        guard !isListening else { return }
        isStandby = name != nil
        self.name = name ?? ""
        self.language = language
        guard await AVAudioApplication.requestRecordPermission() else { throw ActionError(language.pick("اسمح بالميكروفون من الإعدادات.", "Allow the microphone in Settings.")) }
        let speech = await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in done.resume(returning: status) }
        }
        guard speech == .authorized else { throw ActionError(language.pick("اسمح بالتعرّف على الكلام من الإعدادات.", "Allow speech recognition in Settings.")) }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: code)) else {
            throw ActionError(language.pick("هاللغة مو مدعومة للكلام على جهازك.", "This language can't be recognised on this iPhone."))
        }
        self.recognizer = recognizer
        if isStandby, !recognizer.supportsOnDeviceRecognition {
            throw ActionError(language.pick("لازم تنزيل الكلام العربي على الجهاز: الإعدادات ← عام ← لوحة المفاتيح ← ضيف العربية وفعّل الإملاء، وبعد شوي جرّب.",
                                            "Speech for this language must be on the iPhone first: Settings → General → Keyboard → turn on Dictation, then try again in a while."))
        }
        try openEars()
        isListening = true
        failures = 0
        listen()
        if isStandby { keepListening() }
    }

    private func openEars() throws {
        let session = AVAudioSession.sharedInstance()
        if isStandby {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        } else {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
        }
        try session.setActive(true)
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        if input.isVoiceProcessingEnabled == isStandby { try input.setVoiceProcessingEnabled(!isStandby) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw ActionError(language.pick("الميكروفون مو جاهز.", "The microphone is not ready.")) }
        feed.skipsSilence = isStandby
        feed.install(on: input, format: format) { [weak self] level in
            Task { @MainActor in self?.onLevel(level) }
        }
        engine.prepare()
        try engine.start()
    }

    /// Opens the ears again after a call or another app took the microphone.
    private func keepListening() {
        keeper?.cancel()
        keeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.isListening, self.isStandby, !Task.isCancelled else { return }
                if !self.engine.isRunning { self.reopen() }
            }
        }
    }

    private func reopen() {
        do {
            try openEars()
            listen()
            onStandby(true)
        } catch { engine.stop() }
    }

    func stop() {
        isListening = false
        keeper?.cancel()
        generation += 1
        pauseTimer?.cancel()
        task?.cancel()
        feed.request = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        silence()
        heard = ""
        onLevel(0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func listen() {
        guard isListening, let recognizer else { return }
        generation += 1
        let mine = generation
        heard = ""
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        if isStandby { request.contextualStrings = WakeWord(name: name).spoken }
        feed.request = request
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || result?.isFinal == true
            Task { @MainActor in self?.received(text, ended: ended, failed: error != nil, mine) }
        }
    }

    private func received(_ text: String?, ended: Bool, failed: Bool, _ from: Int) {
        guard isListening, from == generation else { return }
        if let text, !text.isEmpty, text != heard {
            if heard.isEmpty { overlapped = isSpeaking }
            heard = text
            failures = 0
            onPartial(text)
            // "Stop" must not wait for the pause.
            if VoiceCommand.parse(text) == .stop { return finishUtterance() }
            pauseTimer?.cancel()
            pauseTimer = Task { [weak self, pause, earlyPause] in
                try? await Task.sleep(for: earlyPause)
                guard !Task.isCancelled else { return }
                self?.onEarly(text)
                try? await Task.sleep(for: pause - earlyPause)
                if !Task.isCancelled { self?.finishUtterance() }
            }
        }
        guard ended else { return }
        if !heard.isEmpty { return finishUtterance() }
        // The recognizer times out during silence. Start again, slower each time it keeps failing.
        failures = failed ? failures + 1 : 0
        guard failures < 30 || isStandby else { stop(); return onFailure(language.pick("توقف التعرّف على الكلام. شغّل الميكروفون من جديد.", "Listening stopped. Turn the microphone on again.")) }
        generation += 1
        let next = generation
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(min(2000, 150 * (self?.failures ?? 0))))
            if self?.generation == next { self?.listen() }
        }
    }

    private func finishUtterance() {
        pauseTimer?.cancel()
        let text = heard, maybeEcho = overlapped
        task?.cancel()
        listen()
        if !text.isEmpty { onUtterance(text, maybeEcho) }
    }

    @objc nonisolated private func interrupted(_ note: Notification) {
        let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        let hasBegun = raw == AVAudioSession.InterruptionType.began.rawValue
        Task { @MainActor in
            guard self.isListening else { return }
            if self.isStandby {
                if hasBegun { self.engine.stop(); self.onStandby(false) } else { self.reopen() }
                return
            }
            guard hasBegun else { return }
            self.stop()
            self.onFailure(self.language.pick("انقطع الصوت (مكالمة أو تطبيق تاني). اضغط الميكروفون لنكمل.", "Audio was interrupted. Tap the microphone to continue."))
        }
    }

    @objc nonisolated private func changed(_ note: Notification) {
        Task { @MainActor in
            guard self.isListening, !self.engine.isRunning else { return }
            self.reopen()
        }
    }

    // MARK: Speaking

    func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: code)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.08
        queued += 1
        // Without echo cancellation it would hear itself.
        if isStandby { feed.isDeaf = true }
        synthesizer.speak(utterance)
    }

    func silence() {
        queued = 0
        synthesizer.stopSpeaking(at: .immediate)
        feed.isDeaf = false
    }
}

extension VoiceIO: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.queued = max(0, self.queued - 1)
            guard self.queued == 0 else { return }
            if self.feed.isDeaf {
                try? await Task.sleep(for: .milliseconds(200))
                guard self.queued == 0 else { return }
                self.feed.isDeaf = false
            }
            self.onQuiet()
        }
    }
}

/// Bridges the real-time audio thread to the recognizer without touching the main actor.
private final class AudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SFSpeechAudioBufferRecognitionRequest?
    private var frame = 0
    private var deaf = false
    private var skips = false
    private var noise: Float = 0.01
    private var voiceUntil = Date.distantPast
    private var before: [AVAudioPCMBuffer] = []

    /// Nothing is passed on while the assistant itself talks.
    var isDeaf: Bool { get { lock.withLock { deaf } } set { lock.withLock { deaf = newValue } } }
    /// Saves battery: the recognizer only works while somebody speaks.
    var skipsSilence: Bool { get { lock.withLock { skips } } set { lock.withLock { skips = newValue } } }

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.withLock { current } }
        set { lock.withLock { current?.endAudio(); current = newValue } }
    }

    func install(on node: AVAudioInputNode, format: AVAudioFormat, level: @escaping @Sendable (Float) -> Void) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [self] buffer, _ in
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0, !isDeaf else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
            let loudness = (sum / Float(buffer.frameLength)).squareRoot()
            pass(buffer, loudness)
            frame += 1
            if frame % 3 == 0 { level(min(1, loudness * 8)) }
        }
    }

    private func pass(_ buffer: AVAudioPCMBuffer, _ loudness: Float) {
        guard skipsSilence else { request?.append(buffer); return }
        // The room's own noise, learned slowly when it rises and quickly when it falls.
        noise += (loudness - noise) * (loudness > noise ? 0.01 : 0.2)
        if loudness > max(0.003, noise * 2.2) { voiceUntil = Date(timeIntervalSinceNow: 1.2) }
        guard Date() < voiceUntil else {
            // Kept, or the first sound of the name would be cut off.
            before.append(buffer)
            if before.count > 8 { before.removeFirst() }
            return
        }
        for b in before { request?.append(b) }
        before = []
        request?.append(buffer)
    }
}
