import Foundation
import SlateMailDomain
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (Apple Intelligence), through the Foundation Models framework on macOS 26 and later.
///
/// On macOS 15, on Macs that aren't eligible, or with Apple Intelligence off, it reports why it's unavailable and
/// never runs. It always runs in-process on this Mac.
public struct AppleFoundationModelsProvider: AIProvider {
    public let kind: AIProviderKind = .appleFoundationModels

    /// The single model the framework exposes.
    public static let modelID = "apple-on-device"
    /// The on-device model's context window, in tokens (Apple's documented limit).
    public static let contextLength = 4_096

    public init() {}

    public func availability() async -> AIAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                return .unavailable(.unsupportedOnThisMac(provider: kind, reason: Self.describe(reason)))
            }
        }
        #endif
        return .unavailable(.unsupportedOnThisMac(provider: kind, reason: "Apple Foundation Models needs macOS 26 or later."))
    }

    public func listModels() async throws(AIProviderError) -> [AIModelInfo] {
        if case .unavailable(let error) = await availability() { throw error }
        return [AIModelInfo(id: Self.modelID, displayName: "Apple on-device model", loadState: .unknown, contextLength: Self.contextLength)]
    }

    public func complete(_ request: AICompletionRequest, modelID: String) async throws(AIProviderError) -> AICompletion {
        guard modelID == Self.modelID else { throw .modelNotFound(provider: kind, model: modelID) }
        if case .unavailable(let error) = await availability() { throw error }
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            return try await respond(request)
        }
        #endif
        throw .unsupportedOnThisMac(provider: kind, reason: "Apple Foundation Models needs macOS 26 or later.")
    }

    #if canImport(FoundationModels)
    @available(macOS 26, iOS 26, *)
    private func respond(_ request: AICompletionRequest) async throws(AIProviderError) -> AICompletion {
        var instructions = request.system
        if case .json(_, let schema) = request.responseFormat {
            // The framework's guided generation needs compile-time types; schemas here are built at run time, so the
            // schema goes in the instructions and the answer is validated by `StructuredOutput`.
            instructions += "\n\n" + StructuredOutput.instructions(for: schema)
        }
        let session = LanguageModelSession(model: .default, instructions: instructions)
        let options = GenerationOptions(temperature: request.temperature, maximumResponseTokens: request.maxOutputTokens)
        do {
            let response = try await session.respond(to: request.prompt, options: options)
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw AIProviderError.invalidResponse(provider: kind, detail: "The model returned an empty answer.") }
            return AICompletion(text: text, providerKind: kind, modelID: Self.modelID, finishReason: .stop)
        } catch let error as AIProviderError {
            throw error
        } catch let error as LanguageModelSession.GenerationError {
            throw Self.map(error)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .server(provider: kind, status: 0, detail: error.localizedDescription)
        }
    }

    @available(macOS 26, iOS 26, *)
    static func map(_ error: LanguageModelSession.GenerationError) -> AIProviderError {
        switch error {
        case .exceededContextWindowSize:
            return .contextTooLong(provider: .appleFoundationModels)
        case .assetsUnavailable:
            return .unsupportedOnThisMac(provider: .appleFoundationModels,
                                         reason: "Apple's on-device model isn't available right now. It may still be downloading.")
        case .guardrailViolation, .refusal:
            return .refused(provider: .appleFoundationModels, detail: error.localizedDescription)
        case .rateLimited, .concurrentRequests:
            return .rateLimited(provider: .appleFoundationModels, retryAfter: nil)
        default:
            return .server(provider: .appleFoundationModels, status: 0, detail: error.localizedDescription)
        }
    }

    @available(macOS 26, iOS 26, *)
    static func describe(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible:
            "This Mac doesn't support Apple Intelligence, so Apple's on-device model can't run here."
        case .appleIntelligenceNotEnabled:
            "Turn on Apple Intelligence in System Settings to use Apple's on-device model."
        case .modelNotReady:
            "Apple's on-device model is still downloading or preparing. Try again later."
        @unknown default:
            "Apple's on-device model isn't available on this Mac."
        }
    }
    #endif
}
