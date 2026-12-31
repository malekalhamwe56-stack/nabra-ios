#if !targetEnvironment(simulator)
import Foundation
import NabraCore
import Network

/// One connection to this iPhone's own developer services, through the local VPN (Direct/ in Rust).
/// Adapted from Autopilot's DirectControl, MIT (Licenses/Autopilot-MIT.txt).
final class PhoneLink: @unchecked Sendable {
    /// Whoever holds this file controls the phone: it stays in the app, is never logged and never backed up.
    static let pairingFile = URL.applicationSupportDirectory.appending(path: "pairing.plist")
    static var isPaired: Bool { FileManager.default.fileExists(atPath: pairingFile.path) }

    static func guardPairingFile() {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: pairingFile.path)
        var file = pairingFile, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    /// The calls below block, so they never run on the main thread or on Swift's own threads.
    private let work = DispatchQueue(label: "app.nabra.phone")
    private let lock = NSLock()
    private var held: OpaquePointer?

    private func swap(_ new: OpaquePointer?) -> OpaquePointer? {
        lock.withLock { defer { held = new }; return held }
    }

    /// Connects unless that is done. The first time ever this downloads Apple's developer image, about 20 MB.
    func connect() async throws {
        if lock.withLock({ held }) != nil { return }
        guard Self.isPaired else { throw ActionError("not paired") }
        try await Loopback.start()
        // Right after pairing, or after joining Wi-Fi, the service can take a few seconds to start listening.
        for attempt in 1... {
            let port = await PairingPort.find() ?? 0
            do {
                do { try await open(port, DiskImage.downloaded) } catch let e as ActionError where e.description.contains("disk image isn't loaded") {
                    try await open(port, try await DiskImage.download())
                }
                return
            } catch let e as ActionError where e.description.contains("pairing service") {
                if attempt < 3 { try await Task.sleep(for: .seconds(2)); continue }
                let wifi = await Self.onWiFi()
                throw ActionError("\(wifi ? "service closed" : "no wifi") (\(e.description), port \(port))")
            }
        }
    }

    /// iOS keeps its pairing service closed while the phone isn't on Wi-Fi.
    private static func onWiFi() async -> Bool {
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        defer { monitor.cancel() }
        for await path in monitor { return path.status == .satisfied }
        return false
    }

    private func open(_ port: UInt16, _ image: URL?) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            work.async { [self] in
                guard let s = sd_open(Loopback.address, port, Self.pairingFile.path, image?.path, nil, { _, _ in }) else {
                    return c.resume(throwing: ActionError("phone control could not start"))
                }
                var err = [CChar](repeating: 0, count: 1024)
                if sd_connect(s, &err, err.count) == 0 {
                    if let old = swap(s) { sd_close(old) }
                    c.resume()
                } else {
                    sd_close(s)
                    c.resume(throwing: ActionError(String(cString: err)))
                }
            }
        }
    }

    func disconnect() {
        let old = swap(nil)
        if let old { sd_cancel(old) }
        work.async { if let old { sd_close(old) } }
        Loopback.stop()
    }

    // MARK: Requests

    private typealias Buffer = UnsafeMutablePointer<CChar>

    private func call<T>(_ body: @escaping (OpaquePointer, Buffer, Int) -> T?) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            work.async { [self] in
                guard let s = lock.withLock({ held }) else { return c.resume(throwing: ActionError("phone control is off")) }
                var err = [CChar](repeating: 0, count: 512)
                // Never sent twice: part of a failed request may have reached the phone.
                if let value = body(s, &err, err.count) { c.resume(returning: value) }
                else { c.resume(throwing: ActionError(String(cString: err))) }
            }
        }
    }

    private func send(_ body: @escaping (OpaquePointer, Buffer, Int) -> Int32) async throws {
        try await call { body($0, $1, $2) == 0 ? () : nil }
    }

    private func text(_ body: @escaping (OpaquePointer, Buffer, Int) -> Buffer?) async throws -> Data {
        try await call { s, err, n in
            guard let t = body(s, err, n) else { return nil }
            defer { sd_free(t) }
            return Data(bytes: t, count: strlen(t))
        }
    }

    struct Page: Decodable {
        struct Item: Decodable { let role, label, value: String; let secure, back: Bool; let x, y: Double }
        let app: String
        let items: [Item]
    }

    func page() async throws -> Page { try JSONDecoder().decode(Page.self, from: try await text(sd_read)) }
    func apps() async throws -> [InstalledApp] { try JSONDecoder().decode([InstalledApp].self, from: try await text(sd_apps)) }

    func launch(_ bundle: String, link: String? = nil) async throws {
        try await send { s, err, n in sd_launch(s, bundle, link, err, n) }
    }

    func home() async throws { try await send { sd_button($0, HidKeys.buttonPage, HidKeys.homeButton, 1, $1, $2) } }

    /// Counts as activity without touching anything, so the screen doesn't lock in the middle of a task.
    func stayAwake() async throws { try await send { sd_touch($0, false, 32768, 32768, $1, $2) } }

    /// Points are shares of the screen, times are milliseconds.
    func stroke(_ points: [(x: Double, y: Double, ms: UInt32)]) async throws {
        func unit(_ v: Double) -> UInt16 { UInt16((min(1, max(0, v)) * 65535).rounded()) }
        let path = points.map { SdPoint(x: unit($0.x), y: unit($0.y), at_ms: $0.ms) }
        try await send { s, err, n in path.withUnsafeBufferPointer { sd_stroke(s, $0.baseAddress, $0.count, err, n) } }
    }

    func key(_ name: String, _ modifiers: [String] = []) async throws {
        guard let held = HidKeys.chord(name, modifiers: modifiers) else { return }
        try await press(held.map { ($0, true) } + held.reversed().map { ($0, false) })
    }

    /// English goes in as key presses. Arabic and emoji have no keys on that keyboard and go through the clipboard;
    /// iOS may then ask the person whether to allow the paste.
    func type(_ text: String) async throws {
        guard let strokes = HidKeys.strokes(text) else {
            try await send { s, err, n in text.withCString { sd_copy(s, $0, err, n) } }
            try await Task.sleep(for: .milliseconds(150))
            try await key("v", ["cmd"])
            return try await Task.sleep(for: .milliseconds(600))
        }
        try await press(strokes.flatMap { s -> [(UInt16, Bool)] in
            let held = (s.option ? [HidKeys.leftAlt] : []) + (s.shift ? [HidKeys.leftShift] : [])
            return held.map { ($0, true) } + [(s.usage, true), (s.usage, false)] + held.reversed().map { ($0, false) }
        })
    }

    private func press(_ events: [(UInt16, Bool)]) async throws {
        try await send { s, err, n in
            for (usage, down) in events {
                let code = sd_key(s, usage, down, err, n)
                if code != 0 { return code }
                usleep(4000)
            }
            return 0
        }
    }
}
#endif
