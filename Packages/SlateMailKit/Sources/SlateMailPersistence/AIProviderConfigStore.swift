import Foundation
import GRDB
import SlateMailDomain

/// One AI provider's configuration. API keys are never stored here: they live in the Keychain (see `apiKeyAccount`).
public struct AIProviderConfigRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "aiProviderConfig"

    public var id: String
    public var kind: AIProviderKind
    /// A user override of the provider's default endpoint. `nil` means the default.
    public var baseURL: String?
    /// The model the user chose. SlateMail never picks or changes it on its own.
    public var modelID: String?
    public var isSelected: Bool
    /// When the user consented to the cloud disclosure, for `cloudConsentModelID` and `cloudConsentVersion`.
    public var cloudConsentAt: Date?
    public var cloudConsentModelID: String?
    public var cloudConsentVersion: Int?
    /// OpenRouter only: route requests exclusively to zero-data-retention endpoints.
    public var requiresZeroDataRetention: Bool
    public var createdAt: Date

    public init(kind: AIProviderKind, baseURL: String? = nil, modelID: String? = nil, isSelected: Bool = false,
                requiresZeroDataRetention: Bool = false, createdAt: Date = .now) {
        self.id = Self.id(for: kind)
        self.kind = kind
        self.baseURL = baseURL
        self.modelID = modelID
        self.isSelected = isSelected
        self.cloudConsentAt = nil
        self.cloudConsentModelID = nil
        self.cloudConsentVersion = nil
        self.requiresZeroDataRetention = requiresZeroDataRetention
        self.createdAt = createdAt
    }

    /// One configuration per provider kind, so the ID is the kind.
    public static func id(for kind: AIProviderKind) -> String { kind.rawValue }

    /// The Keychain account holding this provider's API key.
    public static func apiKeyAccount(for kind: AIProviderKind) -> String { "ai-provider-api-key.v1.\(kind.rawValue)" }

    /// The endpoint in use: the override if set, else the provider's default.
    public var effectiveBaseURL: URL? {
        if let baseURL, let url = URL(string: baseURL) { return url }
        return kind.defaultBaseURL
    }

    /// Whether the stored consent covers `modelID` and the current disclosure `version`.
    public func hasCloudConsent(modelID: String, version: Int) -> Bool {
        cloudConsentAt != nil && cloudConsentModelID == modelID && cloudConsentVersion == version
    }
}

/// Reads and writes AI provider configuration. The schema allows at most one selected provider.
public struct AIProviderConfigStore: Sendable {
    private let writer: any DatabaseWriter

    public init(database: AppDatabase) {
        self.writer = database.writer
    }

    public func all() throws -> [AIProviderConfigRecord] {
        try writer.read { try AIProviderConfigRecord.fetchAll($0) }
    }

    public func config(for kind: AIProviderKind) throws -> AIProviderConfigRecord? {
        try writer.read { try AIProviderConfigRecord.fetchOne($0, key: AIProviderConfigRecord.id(for: kind)) }
    }

    public func selected() throws -> AIProviderConfigRecord? {
        try writer.read { try AIProviderConfigRecord.filter(Column("isSelected") == true).fetchOne($0) }
    }

    /// Inserts or updates a configuration. Never changes which provider is selected: use `select` for that.
    public func save(_ config: AIProviderConfigRecord) throws {
        try writer.write { db in
            var config = config
            let existing = try AIProviderConfigRecord.fetchOne(db, key: config.id)
            config.isSelected = existing?.isSelected ?? false
            if let existing { config.createdAt = existing.createdAt }
            try config.upsert(db)
        }
    }

    /// Makes `kind` the only selected provider, in one transaction.
    public func select(_ kind: AIProviderKind) throws {
        try writer.write { db in
            guard try AIProviderConfigRecord.exists(db, key: AIProviderConfigRecord.id(for: kind)) else {
                throw AIProviderConfigStoreError.notConfigured(kind)
            }
            try db.execute(sql: "UPDATE aiProviderConfig SET isSelected = 0 WHERE isSelected = 1")
            try db.execute(sql: "UPDATE aiProviderConfig SET isSelected = 1 WHERE id = ?",
                           arguments: [AIProviderConfigRecord.id(for: kind)])
        }
    }

    /// Turns AI off: no provider is selected. Configurations are kept.
    public func clearSelection() throws {
        try writer.write { try $0.execute(sql: "UPDATE aiProviderConfig SET isSelected = 0 WHERE isSelected = 1") }
    }

    /// Records the user's consent to the cloud disclosure for one model and disclosure version.
    public func recordCloudConsent(kind: AIProviderKind, modelID: String, version: Int, at date: Date = .now) throws {
        try writer.write { db in
            guard var config = try AIProviderConfigRecord.fetchOne(db, key: AIProviderConfigRecord.id(for: kind)) else {
                throw AIProviderConfigStoreError.notConfigured(kind)
            }
            config.cloudConsentAt = date
            config.cloudConsentModelID = modelID
            config.cloudConsentVersion = version
            try config.update(db)
        }
    }

    /// Withdraws cloud consent. If the provider was selected, it is deselected too, so nothing is sent.
    public func revokeCloudConsent(kind: AIProviderKind) throws {
        try writer.write { db in
            guard var config = try AIProviderConfigRecord.fetchOne(db, key: AIProviderConfigRecord.id(for: kind)) else { return }
            config.cloudConsentAt = nil
            config.cloudConsentModelID = nil
            config.cloudConsentVersion = nil
            config.isSelected = false
            try config.update(db)
        }
    }
}

public enum AIProviderConfigStoreError: Error, Equatable, LocalizedError {
    case notConfigured(AIProviderKind)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let kind): "\(kind.displayName) hasn't been set up yet."
        }
    }
}
