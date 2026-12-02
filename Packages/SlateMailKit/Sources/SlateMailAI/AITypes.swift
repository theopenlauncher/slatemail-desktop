import Foundation
import SlateMailDomain

/// A model a provider offers, as reported by the provider itself.
public struct AIModelInfo: Identifiable, Hashable, Sendable {
    /// Whether the runtime has the model in memory. Only some runtimes report this.
    public enum LoadState: String, Hashable, Sendable {
        case loaded
        /// Installed but not in memory. Most runtimes load it on first use, which can take a while.
        case notLoaded
        /// The runtime doesn't say.
        case unknown
    }

    public let id: String
    public let displayName: String
    public let loadState: LoadState
    /// Maximum context in tokens, when the provider reports it.
    public let contextLength: Int?

    public init(id: String, displayName: String? = nil, loadState: LoadState = .unknown, contextLength: Int? = nil) {
        self.id = id
        self.displayName = displayName ?? id
        self.loadState = loadState
        self.contextLength = contextLength
    }
}

/// Whether a provider can be used right now.
public enum AIAvailability: Equatable, Sendable {
    case available
    case unavailable(AIProviderError)

    public var isAvailable: Bool { self == .available }
}

/// How the model should format its answer.
public enum AIResponseFormat: Equatable, Sendable {
    case text
    /// JSON matching `schema`. Providers that support it receive the schema as a constraint; the answer is
    /// always validated locally as well (see `StructuredOutput`).
    case json(name: String, schema: JSONSchema)
}

/// What email content a request contains. Drives the cloud disclosure, so it must describe the request truthfully.
public struct AIContentManifest: Equatable, Sendable {
    /// The stored messages whose content is included.
    public let messageIDs: [String]
    /// Which parts of those messages are included, in plain words ("sender", "subject", "body excerpt").
    public let fields: [String]
    /// Characters of email-derived text in the prompt.
    public let characterCount: Int
    public let estimatedTokens: Int

    public init(messageIDs: [String], fields: [String], characterCount: Int, estimatedTokens: Int) {
        self.messageIDs = messageIDs
        self.fields = fields
        self.characterCount = characterCount
        self.estimatedTokens = estimatedTokens
    }

    /// A request with no email content (for example the connection test).
    public static let noEmailContent = AIContentManifest(messageIDs: [], fields: [], characterCount: 0, estimatedTokens: 0)

    public var containsEmailContent: Bool { !messageIDs.isEmpty }

    /// One sentence describing what would be sent. Used in consent prompts.
    public var summary: String {
        guard containsEmailContent else { return "No email content." }
        let count = messageIDs.count == 1 ? "1 email" : "\(messageIDs.count) emails"
        let parts = ListFormatter.localizedString(byJoining: fields)
        return "The \(parts) of \(count) (about \(characterCount.formatted()) characters)."
    }
}

/// One completion request. Built by AI features; the router decides nothing about its content.
public struct AICompletionRequest: Identifiable, Sendable {
    public let id: UUID
    /// Instructions for the model.
    public let system: String
    /// The task and any context. Email content in here must be described by `manifest`.
    public let prompt: String
    public let responseFormat: AIResponseFormat
    public let maxOutputTokens: Int
    public let temperature: Double
    public let manifest: AIContentManifest

    public init(id: UUID = UUID(), system: String, prompt: String, responseFormat: AIResponseFormat = .text,
                maxOutputTokens: Int = 1024, temperature: Double = 0.2, manifest: AIContentManifest) {
        self.id = id
        self.system = system
        self.prompt = prompt
        self.responseFormat = responseFormat
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
        self.manifest = manifest
    }
}

/// A model's answer, with the attribution every AI-generated item must carry.
public struct AICompletion: Equatable, Sendable {
    public enum FinishReason: String, Equatable, Sendable {
        case stop
        /// The answer hit `maxOutputTokens` and is cut off.
        case length
        case other
    }

    public let text: String
    public let providerKind: AIProviderKind
    public let modelID: String
    public let finishReason: FinishReason
    public let promptTokens: Int?
    public let completionTokens: Int?

    public init(text: String, providerKind: AIProviderKind, modelID: String, finishReason: FinishReason,
                promptTokens: Int? = nil, completionTokens: Int? = nil) {
        self.text = text
        self.providerKind = providerKind
        self.modelID = modelID
        self.finishReason = finishReason
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }

    public var locality: ProcessingLocality { providerKind.locality }
}

/// The contract every AI runtime implements. Implementations never choose a model on their own.
public protocol AIProvider: Sendable {
    var kind: AIProviderKind { get }
    /// Cheap reachability check: is the runtime there and usable (server running, key valid, OS eligible)?
    func availability() async -> AIAvailability
    /// The models the runtime offers, as it reports them.
    func listModels() async throws(AIProviderError) -> [AIModelInfo]
    /// Runs one completion with exactly `modelID`.
    func complete(_ request: AICompletionRequest, modelID: String) async throws(AIProviderError) -> AICompletion
}
