import Foundation
import FoundationModels
import HuggingFace
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import NabraCore
import Tokenizers

/// Free brains only. No account, no key, no bill.
enum Brain: String, CaseIterable, Identifiable, Sendable {
    /// Apple's server model. The strongest, but Apple has to approve the developer account first.
    case appleCloud
    /// Open model, downloaded once, runs on this iPhone. Understands Arabic directly.
    case qwen4B, qwen2B
    /// The model built into iOS.
    case apple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleCloud: return "Apple Private Cloud"
        case .qwen4B: return "Qwen 3.5 · 4B"
        case .qwen2B: return "Qwen 3.5 · 2B"
        case .apple: return "Apple Intelligence"
        }
    }

    var isDownloaded: Bool { self == .qwen4B || self == .qwen2B }
    /// Metal work is not allowed in the background.
    var usesGPU: Bool { isDownloaded }
    /// Apple's models don't speak Arabic yet, so the app translates on the device around them.
    var needsEnglish: Bool { !isDownloaded }

    var downloadSize: String { self == .qwen4B ? "3.1 GB" : "1.8 GB" }

    /// iPhones with 12 GB get Apple's 20-billion-parameter on-device model. Smaller ones get a 3-billion one, which Qwen beats in Arabic.
    private static let isLargeDevice = ProcessInfo.processInfo.physicalMemory > 10_000_000_000

    /// Strongest first for this iPhone.
    static let ranked: [Brain] = isLargeDevice ? [.appleCloud, .apple, .qwen4B, .qwen2B] : [.appleCloud, .qwen2B, .apple, .qwen4B]

    // MARK: Models

    private static let qwen4 = #huggingFaceLanguageModel(
        configuration: ModelConfiguration(id: "mlx-community/Qwen3.5-4B-4bit", extraEOSTokens: ["<|im_end|>"]))
    private static let qwen2 = #huggingFaceLanguageModel(configuration: LLMRegistry.qwen3_5_2b_4bit)

    var localModel: MLXLanguageModel? {
        switch self {
        case .qwen4B: return Self.qwen4
        case .qwen2B: return Self.qwen2
        default: return nil
        }
    }

    enum Status: Equatable, Sendable { case ready, downloading, notDownloaded, off, unsupported, needsApproval, limitReached }

    func status() async -> Status {
        switch self {
        case .appleCloud:
            #if APPLE_CLOUD
            let model = PrivateCloudComputeLanguageModel()
            guard model.isAvailable else { return .unsupported }
            return model.quotaUsage.isLimitReached ? .limitReached : .ready
            #else
            // Without Apple's approval even asking would crash the app, so this is a build setting.
            return .needsApproval
            #endif
        case .apple:
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(.appleIntelligenceNotEnabled): return .off
            case .unavailable(.modelNotReady): return .downloading
            default: return .unsupported
            }
        case .qwen4B, .qwen2B:
            #if targetEnvironment(simulator)
            return .unsupported
            #else
            switch await localModel!.availability {
            case .available: return .ready
            case .downloading: return .downloading
            case .unavailable(.deviceNotCapable): return .unsupported
            default: return .notDownloaded
            }
            #endif
        }
    }

    // MARK: Thinking

    /// Characters of prompt. Small enough to answer fast, large enough to see the page.
    private var budget: Int {
        switch self {
        case .appleCloud: return 24_000
        case .apple: return SystemLanguageModel.default.contextSize >= 8000 ? 14_000 : 6_000
        case .qwen4B, .qwen2B: return 5_000
        }
    }

    func think(_ step: StepContext) async throws -> Decision {
        switch self {
        case .appleCloud:
            #if APPLE_CLOUD
            return try await ask(PrivateCloudComputeLanguageModel(), step)
            #else
            throw ActionError("Apple Private Cloud is not enabled in this build")
            #endif
        case .apple: return try await ask(SystemLanguageModel.default, step)
        case .qwen4B, .qwen2B: return try await ask(localModel!, step)
        }
    }

    private func ask(_ model: some FoundationModels.LanguageModel, _ step: StepContext) async throws -> Decision {
        let instructions = StepContext.instructions(mode: step.mode, language: step.language)
        let session = LanguageModelSession(model: model) { instructions }
        let answer = try await session.respond(to: step.prompt(budget: budget), generating: NextStep.self,
                                               options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 400)).content
        guard let kind = Decision.Kind(rawValue: answer.step) else { throw ActionError("Unknown step \(answer.step)") }
        return Decision(kind, element: answer.element, text: answer.text, date: answer.date, say: answer.say)
    }
}

/// The only shape the model can answer in. The grammar is enforced while it writes, so the reply always parses.
@Generable
struct NextStep {
    @Guide(description: "What the screen shows and why this step, in at most 12 words")
    var reason: String
    @Guide(description: "The next step", .anyOf([
        "tap", "type", "type_and_submit", "scroll_down", "scroll_up", "back", "open", "search", "home",
        "reminder", "event", "wait", "ask", "done",
    ]))
    var step: String
    @Guide(description: "Control number for tap and type, otherwise 0")
    var element: Int
    @Guide(description: "Text, address, app name or title for this step, otherwise empty")
    var text: String
    @Guide(description: "ISO 8601 date for reminder and event, otherwise empty")
    var date: String
    @Guide(description: "Words for the user, only for ask and done, otherwise empty")
    var say: String
}
