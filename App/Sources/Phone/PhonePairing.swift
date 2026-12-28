import AVFAudio
import NabraCore
import Observation
import UserNotifications

/// Pairs the iPhone with Nabra on the iPhone itself: Settings finds Nabra as if it were a computer and asks for a code.
/// Adapted from Autopilot's PhonePairing, MIT (Licenses/Autopilot-MIT.txt).
@MainActor
@Observable
final class PhonePairing {
    enum State: Equatable {
        case idle, waiting(code: String?, isRetry: Bool), failed(String)
    }

    private(set) var state = State.idle
    #if targetEnvironment(simulator)
    private(set) var isPaired = false
    func start(language: AppLanguage) { state = .failed("Not in the Simulator") }
    func cancel() {}
    func forget() {}
    #else
    private(set) var isPaired = PhoneLink.isPaired
    @ObservationIgnored private var pairing: OpaquePointer?
    @ObservationIgnored private var service: NetService?
    @ObservationIgnored private let awake = StayAwake()
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var language = AppLanguage.ar

    func start(language: AppLanguage) {
        guard pairing == nil else { return }
        self.language = language
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        guard let p = sd_pair_new("Nabra", "skydive \(Bundle.main.bundleIdentifier ?? "nabra")") else {
            return state = .failed(language.pick("ما قدرت أجهّز الاقتران.", "Pairing could not start."))
        }
        pairing = p
        advertise(p)
        // Settings pairs while Nabra is in the background, where iOS would otherwise pause it within seconds.
        awake.start()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
        state = .waiting(code: nil, isRetry: false)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled { self?.cancel() }
        }

        let path = PhoneLink.pairingFile.path, pointer = UInt(bitPattern: p)
        let context = UInt(bitPattern: Unmanaged.passRetained(self).toOpaque())
        Thread.detachNewThread {
            var err = [CChar](repeating: 0, count: 512)
            let code = sd_pair_wait(OpaquePointer(bitPattern: pointer), path, UnsafeMutableRawPointer(bitPattern: context), { c, text in
                guard let text else { return }
                let code = String(cString: text), c = UInt(bitPattern: c)
                Task { @MainActor in PhonePairing.from(c)?.show(code) }
            }, { c, _ in
                let c = UInt(bitPattern: c)
                Task { @MainActor in PhonePairing.from(c)?.retry() }
            }, &err, err.count)
            let why = String(cString: err)
            Task { @MainActor in
                PhonePairing.from(context)?.finish(code == 0, why)
                if let raw = UnsafeRawPointer(bitPattern: context) { Unmanaged<PhonePairing>.fromOpaque(raw).release() }
            }
        }
    }

    private static func from(_ context: UInt) -> PhonePairing? {
        UnsafeRawPointer(bitPattern: context).map { Unmanaged<PhonePairing>.fromOpaque($0).takeUnretainedValue() }
    }

    func cancel() { if let pairing { sd_pair_cancel(pairing) } }

    func forget() {
        try? FileManager.default.removeItem(at: PhoneLink.pairingFile)
        isPaired = false
    }

    private func advertise(_ p: OpaquePointer) {
        var record: [String: Data] = [:]
        for line in String(cString: sd_pair_txt(p)).split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            record[String(line[..<eq])] = Data(line[line.index(after: eq)...].utf8)
        }
        let s = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.", name: String(cString: sd_pair_service(p)), port: Int32(sd_pair_port(p)))
        s.setTXTRecord(NetService.data(fromTXTRecord: record))
        s.publish()
        service = s
    }

    private func show(_ code: String) {
        state = .waiting(code: code, isRetry: false)
        let note = UNMutableNotificationContent()
        note.title = language.pick("رمز الاقتران: \(code)", "Pairing code: \(code)")
        note.body = language.pick("اكتبه بالإعدادات. لا تعطيه لحدا.", "Type it in Settings. Don't share it.")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pairing", content: note, trigger: nil))
    }

    private func retry() { if case .waiting = state { state = .waiting(code: nil, isRetry: true) } }

    private func finish(_ ok: Bool, _ why: String) {
        service?.stop()
        service = nil
        awake.stop()
        timeout?.cancel()
        if let pairing { sd_pair_free(pairing) }
        pairing = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["pairing"])
        if ok { PhoneLink.guardPairingFile() }
        isPaired = PhoneLink.isPaired
        state = ok || why == "cancelled" ? .idle : .failed(why)
    }
    #endif
}

/// Plays silence, which keeps the app running in the background when the microphone is off.
@MainActor
final class StayAwake {
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil, let url = Bundle.main.url(forResource: "silence", withExtension: "wav") else { return }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord { try? session.setCategory(.playback, options: .mixWithOthers) }
        try? session.setActive(true)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.numberOfLoops = -1
        player?.play()
    }

    func stop() { player?.stop(); player = nil }
}
