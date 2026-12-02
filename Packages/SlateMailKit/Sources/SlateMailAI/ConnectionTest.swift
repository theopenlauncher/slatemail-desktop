import Foundation
import SlateMailDomain

/// The result of Settings → AI → Test Connection.
public struct ConnectionTestResult: Equatable, Sendable {
    public enum ModelCheck: Equatable, Sendable {
        /// The model produced an answer to a short fixed prompt (no email content).
        case responded(seconds: Double)
        /// The runtime doesn't list the model.
        case notListed
        case failed(AIProviderError)
        /// Generation wasn't tried (cloud: avoids spending credit; or no model chosen).
        case skipped
    }

    public let availability: AIAvailability
    public let models: [AIModelInfo]
    public let modelCheck: ModelCheck

    public init(availability: AIAvailability, models: [AIModelInfo], modelCheck: ModelCheck) {
        self.availability = availability
        self.models = models
        self.modelCheck = modelCheck
    }
}

public enum ConnectionTest {
    /// A fixed prompt with no email content, used to prove the model actually loads and answers.
    static let probe = AICompletionRequest(
        system: "You are checking that a connection works.",
        prompt: "Reply with the single word: Ready",
        maxOutputTokens: 256, temperature: 0, manifest: .noEmailContent)

    /// Checks availability, lists models and, for on-device providers with a chosen model, runs one tiny completion.
    public static func run(provider: any AIProvider, modelID: String?) async -> ConnectionTestResult {
        let availability = await provider.availability()
        guard availability.isAvailable else {
            return ConnectionTestResult(availability: availability, models: [], modelCheck: .skipped)
        }
        let models: [AIModelInfo]
        do {
            models = try await provider.listModels()
        } catch {
            return ConnectionTestResult(availability: .unavailable(error), models: [], modelCheck: .skipped)
        }
        guard let modelID, !modelID.isEmpty else {
            return ConnectionTestResult(availability: availability, models: models, modelCheck: .skipped)
        }
        guard models.contains(where: { $0.id == modelID }) else {
            return ConnectionTestResult(availability: availability, models: models, modelCheck: .notListed)
        }
        guard provider.kind.locality == .onDevice else {
            return ConnectionTestResult(availability: availability, models: models, modelCheck: .skipped)
        }
        let started = ContinuousClock.now
        do {
            _ = try await provider.complete(probe, modelID: modelID)
            let elapsed = ContinuousClock.now - started
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            return ConnectionTestResult(availability: availability, models: models, modelCheck: .responded(seconds: seconds))
        } catch {
            return ConnectionTestResult(availability: availability, models: models, modelCheck: .failed(error))
        }
    }
}
