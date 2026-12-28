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
    private var code: String { language.pick("ar-SA", "en-US") }
    var isSpeaking: Bool { queued > 0 || synthesizer.isSpeaking }

    override init() {
        super.init()
        synthesizer.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
                                               name: AVAudioSession.interruptionNotification, object: nil)
    }

    // MARK: Listening

    func start(language: AppLanguage) async throws {
        guard !isListening else { return }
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

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
        try session.setActive(true)
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw ActionError(language.pick("الميكروفون مو جاهز.", "The microphone is not ready.")) }
        feed.install(on: input, format: format) { [weak self] level in
            Task { @MainActor in self?.onLevel(level) }
        }
        engine.prepare()
        try engine.start()
        isListening = true
        failures = 0
        listen()
    }

    func stop() {
        isListening = false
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
        guard failures < 30 else { stop(); return onFailure(language.pick("توقف التعرّف على الكلام. شغّل الميكروفون من جديد.", "Listening stopped. Turn the microphone on again.")) }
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
        guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor in
            guard self.isListening else { return }
            self.stop()
            self.onFailure(self.language.pick("انقطع الصوت (مكالمة أو تطبيق تاني). اضغط الميكروفون لنكمل.", "Audio was interrupted. Tap the microphone to continue."))
        }
    }

    // MARK: Speaking

    func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: code)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.08
        queued += 1
        synthesizer.speak(utterance)
    }

    func silence() {
        queued = 0
        synthesizer.stopSpeaking(at: .immediate)
    }
}

extension VoiceIO: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.queued = max(0, self.queued - 1) }
    }
}

/// Bridges the real-time audio thread to the recognizer without touching the main actor.
private final class AudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SFSpeechAudioBufferRecognitionRequest?
    private var frame = 0

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.withLock { current } }
        set { lock.withLock { current?.endAudio(); current = newValue } }
    }

    func install(on node: AVAudioInputNode, format: AVAudioFormat, level: @escaping @Sendable (Float) -> Void) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [self] buffer, _ in
            request?.append(buffer)
            frame += 1
            guard frame % 3 == 0, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
            level(min(1, (sum / Float(buffer.frameLength)).squareRoot() * 8))
        }
    }
}
