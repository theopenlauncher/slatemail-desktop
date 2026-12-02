import Foundation
import OSLog
import SlateMailDomain
import SlateMailPersistence
import SlateMailSecurity

/// Creates provider instances from stored configuration.
public protocol AIProviderMaking: Sendable {
    func makeProvider(for config: AIProviderConfigRecord) throws(AIProviderError) -> any AIProvider
    /// Whether the credentials the provider needs (an API key for cloud) are present.
    func hasRequiredCredentials(for kind: AIProviderKind) -> Bool
}

/// The production factory: reads API keys from the Keychain and builds the matching provider.
public struct AIProviderFactory: AIProviderMaking {
    private let secrets: any SecretStore
    private let session: URLSession

    public init(secrets: any SecretStore, session: URLSession) {
        self.secrets = secrets
        self.session = session
    }

    public func makeProvider(for config: AIProviderConfigRecord) throws(AIProviderError) -> any AIProvider {
        switch config.kind {
        case .jan, .ollama, .lmStudio:
            return try LocalHTTPProvider(kind: config.kind, baseURL: config.baseURL, apiKey: try apiKey(for: config.kind), session: session)
        case .openRouter:
            return OpenRouterProvider(apiKey: try apiKey(for: .openRouter), requiresZeroDataRetention: config.requiresZeroDataRetention,
                                      session: session)
        case .appleFoundationModels:
            return AppleFoundationModelsProvider()
        }
    }

    public func hasRequiredCredentials(for kind: AIProviderKind) -> Bool {
        guard kind == .openRouter else { return true }
        do {
            return !(try apiKey(for: kind) ?? "").isEmpty
        } catch {
            return false
        }
    }

    public func apiKey(for kind: AIProviderKind) throws(AIProviderError) -> String? {
        do {
            return try secrets.data(for: AIProviderConfigRecord.apiKeyAccount(for: kind)).map { String(decoding: $0, as: UTF8.self) }
        } catch {
            throw .keychain(provider: kind, detail: error.localizedDescription)
        }
    }
}

/// Exactly what a cloud provider would receive, shown before the user consents. Its text is versioned: consent
/// is stored per model and per `currentVersion`, so changing what this says requires consent again.
public struct CloudDisclosure: Equatable, Sendable {
    /// Bump when the disclosure's meaning changes.
    public static let currentVersion = 1

    public let providerKind: AIProviderKind
    public let modelID: String
    public let requiresZeroDataRetention: Bool
    /// What a specific request contains, for one-off consent. `nil` when consenting to select the provider.
    public let manifest: AIContentManifest?

    public init(providerKind: AIProviderKind, modelID: String, requiresZeroDataRetention: Bool, manifest: AIContentManifest? = nil) {
        self.providerKind = providerKind
        self.modelID = modelID
        self.requiresZeroDataRetention = requiresZeroDataRetention
        self.manifest = manifest
    }

    public var title: String {
        manifest == nil ? "Use \(providerKind.displayName) for AI?" : "Send this request to \(providerKind.displayName)?"
    }

    /// The disclosure, paragraph by paragraph. Every statement here is either enforced by SlateMail's code or
    /// explicitly attributed to the provider.
    public var paragraphs: [String] {
        var result: [String] = []
        if let manifest {
            result.append("SlateMail will send this one request to \(providerKind.displayName) (openrouter.ai), which passes it to a company that runs \(modelID). It contains: \(manifest.summary)")
        } else {
            result.append("When you use an AI feature, SlateMail sends the email content that feature needs to \(providerKind.displayName) (openrouter.ai), which passes it to a company that runs \(modelID). That can include the sender, recipients, date, subject and body text of the emails involved. Your email leaves this Mac.")
        }
        var policy = "SlateMail asks \(providerKind.displayName) to use only providers that don't collect your data (data_collection: deny)"
        policy += requiresZeroDataRetention ? ", and only zero-data-retention endpoints." : "."
        policy += " \(providerKind.displayName) and the model's provider apply these rules and their own retention policies, which differ between providers. SlateMail can't verify them."
        result.append(policy)
        if manifest == nil {
            result.append("Nothing is sent until you use an AI feature. Your API key stays in your Keychain. You can switch back to a provider on this Mac at any time in Settings → AI.")
        } else {
            result.append("Your choice applies to this request only. SlateMail never sends email to the cloud on its own.")
        }
        return result
    }
}

/// An offer, attached to a local failure, to run that one request in the cloud. Only made when the user's
/// preference allows it and a cloud provider is fully configured with consent.
public struct CloudOffer: Equatable, Sendable {
    public let requestID: UUID
    public let disclosure: CloudDisclosure

    /// Call only after the user explicitly approved `disclosure`. The grant covers this request and model only,
    /// and is never stored.
    public func grantConsent() -> CloudConsentGrant {
        CloudConsentGrant(requestID: requestID, providerKind: disclosure.providerKind, modelID: disclosure.modelID)
    }
}

/// The user's one-off approval of a `CloudOffer`.
public struct CloudConsentGrant: Equatable, Sendable {
    let requestID: UUID
    let providerKind: AIProviderKind
    let modelID: String
}

public enum AIRouterError: Error, Equatable, Sendable, LocalizedError {
    case noProviderSelected
    case noModelSelected(AIProviderKind)
    /// The selected cloud provider lacks consent for its current model and disclosure version.
    case cloudConsentRequired(CloudDisclosure)
    case configuration(String)
    /// The selected provider failed. `cloudOffer` is set only when the user's preference allows offering cloud.
    case providerFailed(AIProviderError, cloudOffer: CloudOffer?)
    /// A cloud grant didn't match the request, or cloud settings changed since the offer.
    case cloudOfferNoLongerValid

    public var errorDescription: String? {
        switch self {
        case .noProviderSelected: "No AI provider is selected. Choose one in Settings → AI."
        case .noModelSelected(let kind): "Choose a model for \(kind.displayName) in Settings → AI."
        case .cloudConsentRequired(let disclosure): "\(disclosure.providerKind.displayName) needs your consent for \(disclosure.modelID) before it can be used."
        case .configuration(let detail): detail
        case .providerFailed(let error, _): error.errorDescription
        case .cloudOfferNoLongerValid: "Cloud settings changed, so the request wasn't sent. Try again."
        }
    }
}

/// Runs requests with the provider and model the user selected, and nothing else.
///
/// - Never switches provider or model on its own, and never falls back to cloud automatically.
/// - Uses a cloud provider only with stored consent for its current model, or a one-off `CloudConsentGrant`.
public struct AIRouter: Sendable {
    private let configs: AIProviderConfigStore
    private let factory: any AIProviderMaking
    private let fallbackPolicy: @Sendable () async -> CloudFallbackPolicy
    private static let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "AIRouter")

    public init(configs: AIProviderConfigStore, factory: any AIProviderMaking,
                fallbackPolicy: @escaping @Sendable () async -> CloudFallbackPolicy) {
        self.configs = configs
        self.factory = factory
        self.fallbackPolicy = fallbackPolicy
    }

    /// Runs `request` with the selected provider and model.
    public func complete(_ request: AICompletionRequest) async throws(AIRouterError) -> AICompletion {
        let config = try loadSelected()
        guard let modelID = config.modelID, !modelID.isEmpty else { throw .noModelSelected(config.kind) }
        if config.kind.locality == .cloud,
           !config.hasCloudConsent(modelID: modelID, version: CloudDisclosure.currentVersion) {
            throw .cloudConsentRequired(CloudDisclosure(providerKind: config.kind, modelID: modelID,
                                                        requiresZeroDataRetention: config.requiresZeroDataRetention))
        }

        do throws(AIProviderError) {
            let provider = try factory.makeProvider(for: config)
            let completion = try await provider.complete(request, modelID: modelID)
            Self.logger.info("Completion by \(config.kind.rawValue, privacy: .public) succeeded")
            return completion
        } catch {
            Self.logger.error("Completion by \(config.kind.rawValue, privacy: .public) failed")
            let offer = config.kind.locality == .onDevice && error.isRuntimeFailure ? await cloudOffer(for: request) : nil
            throw .providerFailed(error, cloudOffer: offer)
        }
    }

    /// Runs one request in the cloud after the user approved a `CloudOffer`. Checks again that the preference still
    /// allows it and that the cloud configuration is the one the user saw.
    public func complete(_ request: AICompletionRequest, cloudGrant grant: CloudConsentGrant) async throws(AIRouterError) -> AICompletion {
        guard grant.requestID == request.id, let offer = await cloudOffer(for: request),
              offer.disclosure.providerKind == grant.providerKind, offer.disclosure.modelID == grant.modelID else {
            throw .cloudOfferNoLongerValid
        }
        let config: AIProviderConfigRecord?
        do {
            config = try configs.config(for: grant.providerKind)
        } catch {
            throw .configuration("SlateMail couldn't read its AI settings. \(error.localizedDescription)")
        }
        guard let config else { throw .cloudOfferNoLongerValid }
        do throws(AIProviderError) {
            let provider = try factory.makeProvider(for: config)
            Self.logger.info("Running one approved request with \(grant.providerKind.rawValue, privacy: .public)")
            return try await provider.complete(request, modelID: grant.modelID)
        } catch {
            throw .providerFailed(error, cloudOffer: nil)
        }
    }

    private func loadSelected() throws(AIRouterError) -> AIProviderConfigRecord {
        let selected: AIProviderConfigRecord?
        do {
            selected = try configs.selected()
        } catch {
            throw .configuration("SlateMail couldn't read its AI settings. \(error.localizedDescription)")
        }
        guard let selected else { throw .noProviderSelected }
        return selected
    }

    /// A cloud offer, only if the user's preference allows offers and a cloud provider has a model, a key
    /// (checked by the factory) and stored consent for that model.
    private func cloudOffer(for request: AICompletionRequest) async -> CloudOffer? {
        guard await fallbackPolicy() == .askEachTime else { return nil }
        let cloud: AIProviderConfigRecord?
        do {
            cloud = try configs.config(for: .openRouter)
        } catch {
            Self.logger.error("Couldn't read cloud configuration for a fallback offer")
            return nil
        }
        guard let cloud, let modelID = cloud.modelID, !modelID.isEmpty,
              cloud.hasCloudConsent(modelID: modelID, version: CloudDisclosure.currentVersion),
              factory.hasRequiredCredentials(for: .openRouter) else { return nil }
        return CloudOffer(requestID: request.id, disclosure: CloudDisclosure(
            providerKind: .openRouter, modelID: modelID, requiresZeroDataRetention: cloud.requiresZeroDataRetention,
            manifest: request.manifest))
    }
}
