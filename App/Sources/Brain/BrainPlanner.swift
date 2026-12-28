import Foundation
import FoundationModels
import NabraCore
import Translation

/// Tries the chosen brain, then the next ready one if it fails, for example when the daily allowance runs out.
struct BrainPlanner: Planner {
    typealias Think = @Sendable () async throws -> Decision
    let brains: [Brain]
    /// Runs the thinking with Nabra in front, then goes back to the app that was there. Nil in the browser, where Nabra is always in front.
    var inForeground: (@Sendable (@escaping Think) async throws -> Decision)?

    func decide(_ step: StepContext) async throws -> Decision {
        var last: Error = ActionError(step.language.pick("ما في نموذج جاهز. نزّل واحد من الإعدادات.", "No model is ready. Download one in Settings."))
        for brain in brains {
            do {
                guard brain.needsEnglish, step.language == .ar else { return try await think(brain, step) }
                let decision = try await think(brain, ArabicBridge.toEnglish(step))
                return try await ArabicBridge.toArabic(decision)
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                last = error
            }
        }
        throw last
    }

    private func think(_ brain: Brain, _ step: StepContext) async throws -> Decision {
        guard let inForeground else { return try await brain.think(step) }
        // iPhones never let an app use the GPU in the background.
        if brain.usesGPU { return try await inForeground { try await brain.think(step) } }
        do { return try await brain.think(step) } catch LanguageModelError.rateLimited {
            // Apple's model has a small allowance in the background and none in front.
            return try await inForeground { try await brain.think(step) }
        }
    }
}

/// On-device, free translation around models that don't know Arabic.
enum ArabicBridge {
    static let arabic = Locale.Language(identifier: "ar"), english = Locale.Language(identifier: "en")

    static func isInstalled() async -> Bool {
        let there = await LanguageAvailability().status(from: arabic, to: english)
        let back = await LanguageAvailability().status(from: english, to: arabic)
        return there == .installed && back == .installed
    }

    static func toEnglish(_ step: StepContext) async throws -> StepContext {
        var s = step
        let frame = step.frame, shown = Array(frame.elements.prefix(80))
        // One batch, in a fixed order: goal, hint, title, text, then memory, history and controls.
        let source = [step.goal, step.hint, frame.title, String(frame.text.prefix(6000))] + step.memory + step.history + shown.map(\.label)
        let out = try await translate(source, from: arabic, to: english) { $0.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) } }
        var rest = out.dropFirst(4)
        s.language = .en
        s.goal = out[0]
        s.hint = out[1]
        s.memory = Array(rest.prefix(step.memory.count)); rest = rest.dropFirst(step.memory.count)
        s.history = Array(rest.prefix(step.history.count)); rest = rest.dropFirst(step.history.count)
        let elements = zip(shown, rest).map { e, label in
            ScreenElement(id: e.id, role: e.role, label: label, value: e.value, isSecure: e.isSecure, center: e.center)
        }
        s.frame = ScreenFrame(address: frame.address, title: out[2], elements: elements, text: out[3])
        return s
    }

    static func toArabic(_ d: Decision) async throws -> Decision {
        var r = d
        let writes: Set<Decision.Kind> = [.type, .typeAndSubmit, .search, .reminder, .event]
        let out = try await translate([d.say, writes.contains(d.kind) ? d.text : ""], from: english, to: arabic) { $0.contains(where: \.isLetter) }
        r.say = out[0]
        if writes.contains(d.kind) { r.text = out[1].isEmpty ? d.text : out[1] }
        return r
    }

    private static func translate(_ all: [String], from: Locale.Language, to: Locale.Language, where needs: (String) -> Bool) async throws -> [String] {
        let requests = all.enumerated().filter { needs($0.element) }
            .map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        guard !requests.isEmpty else { return all }
        var out = all
        let session = TranslationSession(installedSource: from, target: to)
        for r in try await session.translations(from: requests) {
            if let i = r.clientIdentifier.flatMap(Int.init) { out[i] = r.targetText }
        }
        return out
    }
}
