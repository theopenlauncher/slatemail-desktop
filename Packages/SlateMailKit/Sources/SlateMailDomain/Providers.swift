import Foundation

/// Where AI inference happens. Drives every privacy disclosure in the app.
public enum ProcessingLocality: String, Codable, Sendable {
    /// Runs on this Mac. Email content does not leave the device.
    case onDevice
    /// Runs on a remote service. Email content is sent over the network.
    case cloud
}

/// The AI runtimes SlateMail is designed to support. Integrations arrive in Milestone 4.
public enum AIProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case jan
    case ollama
    case lmStudio
    case appleFoundationModels
    case openRouter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jan: "Jan"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .appleFoundationModels: "Apple Foundation Models"
        case .openRouter: "OpenRouter"
        }
    }

    public var locality: ProcessingLocality {
        self == .openRouter ? .cloud : .onDevice
    }

    /// Default endpoint for HTTP-based runtimes; `nil` for in-process frameworks.
    public var defaultBaseURL: URL? {
        switch self {
        case .jan: URL(string: "http://127.0.0.1:1337/v1")
        case .ollama: URL(string: "http://127.0.0.1:11434/v1")
        case .lmStudio: URL(string: "http://127.0.0.1:1234/v1")
        case .openRouter: URL(string: "https://openrouter.ai/api/v1")
        case .appleFoundationModels: nil
        }
    }
}

/// Email providers SlateMail is designed to support. Gmail arrives in Milestone 3, the others in Milestone 8.
public enum EmailProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case gmail
    case outlook
    case iCloud
    case imap

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gmail: "Gmail"
        case .outlook: "Outlook / Microsoft 365"
        case .iCloud: "iCloud Mail"
        case .imap: "Other IMAP"
        }
    }

    /// The roadmap milestone in which this provider becomes available.
    public var plannedMilestone: Int {
        self == .gmail ? 3 : 8
    }
}

/// A connected email account as far as the UI needs to know.
public struct ConnectedAccount: Equatable, Sendable, Identifiable {
    public let id: String
    public let provider: EmailProviderKind
    public let emailAddress: String

    public init(id: String, provider: EmailProviderKind, emailAddress: String) {
        self.id = id
        self.provider = provider
        self.emailAddress = emailAddress
    }
}

/// The AI configuration currently selected by the user.
public struct SelectedAIProvider: Equatable, Sendable {
    public let kind: AIProviderKind
    public let modelID: String
    /// Whether the user has acknowledged the cloud disclosure. Always `true` for on-device providers.
    public let hasCloudConsent: Bool
    /// Where requests go: a loopback URL for local servers, the provider's API for cloud, `nil` in-process.
    public let endpoint: String?
    /// Cloud only: requests are restricted to zero-data-retention endpoints.
    public let requiresZeroDataRetention: Bool

    public init(kind: AIProviderKind, modelID: String, hasCloudConsent: Bool, endpoint: String? = nil,
                requiresZeroDataRetention: Bool = false) {
        self.kind = kind
        self.modelID = modelID
        self.hasCloudConsent = kind.locality == .onDevice ? true : hasCloudConsent
        self.endpoint = endpoint
        self.requiresZeroDataRetention = requiresZeroDataRetention
    }
}
