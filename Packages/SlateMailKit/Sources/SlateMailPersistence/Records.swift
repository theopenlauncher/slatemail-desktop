import Foundation
import GRDB
import SlateMailDomain

// GRDB records mirror the schema in Schema.swift. Records for task, deadline, event, follow-up, briefing and
// provider-config tables are added with the features that write them (Milestones 4–6).

public struct AccountRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "account"
    public var id: String
    public var provider: EmailProviderKind
    public var emailAddress: String
    public var displayName: String?
    public var createdAt: Date

    public init(id: String, provider: EmailProviderKind, emailAddress: String, displayName: String?, createdAt: Date) {
        self.id = id
        self.provider = provider
        self.emailAddress = emailAddress
        self.displayName = displayName
        self.createdAt = createdAt
    }
}

public struct FolderRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "folder"
    public enum Kind: String, Codable, Sendable { case inbox, sent, drafts, trash, spam, archive, label }

    public var id: String
    public var accountId: String
    public var providerFolderID: String
    public var name: String
    public var kind: Kind
    public var unreadCount: Int

    public init(accountId: String, providerFolderID: String, name: String, kind: Kind, unreadCount: Int = 0) {
        self.id = Self.id(accountID: accountId, providerFolderID: providerFolderID)
        self.accountId = accountId
        self.providerFolderID = providerFolderID
        self.name = name
        self.kind = kind
        self.unreadCount = unreadCount
    }

    /// The deterministic local ID of a provider folder or label.
    public static func id(accountID: String, providerFolderID: String) -> String {
        StableID.make(accountID, providerFolderID)
    }
}

public struct ThreadRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "thread"
    public var id: String
    public var accountId: String
    public var providerThreadID: String
    public var subject: String
    public var lastMessageAt: Date

    public init(accountId: String, providerThreadID: String, subject: String, lastMessageAt: Date) {
        self.id = StableID.make(accountId, providerThreadID)
        self.accountId = accountId
        self.providerThreadID = providerThreadID
        self.subject = subject
        self.lastMessageAt = lastMessageAt
    }
}

public struct MessageRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "message"
    public enum BodyState: String, Codable, Sendable { case metadataOnly, full }

    public var id: String
    public var accountId: String
    public var threadId: String
    public var providerMessageID: String
    public var rfc822MessageID: String?
    public var fromName: String?
    public var fromAddress: String
    public var toJSON: String
    public var ccJSON: String
    public var date: Date
    public var subject: String
    public var snippet: String
    public var bodyText: String?
    public var bodyHTML: String?
    public var bodyState: BodyState
    public var isRead: Bool
    public var isFlagged: Bool
    public var hasAttachments: Bool
    public var providerHistoryID: String?
    /// Problems met while decoding this message (malformed MIME, unknown charset). `nil` when it decoded cleanly.
    public var parseIssues: String?

    public init(
        accountId: String, threadId: String, providerMessageID: String, rfc822MessageID: String? = nil,
        from: EmailAddress, to: [EmailAddress] = [], cc: [EmailAddress] = [], date: Date, subject: String,
        snippet: String, bodyText: String? = nil, bodyHTML: String? = nil, isRead: Bool = false,
        isFlagged: Bool = false, hasAttachments: Bool = false, providerHistoryID: String? = nil,
        bodyState: BodyState? = nil, parseIssues: String? = nil
    ) {
        self.id = StableID.make(accountId, providerMessageID)
        self.accountId = accountId
        self.threadId = threadId
        self.providerMessageID = providerMessageID
        self.rfc822MessageID = rfc822MessageID
        self.fromName = from.name
        self.fromAddress = from.address
        self.toJSON = Self.encode(to)
        self.ccJSON = Self.encode(cc)
        self.date = date
        self.subject = subject
        self.snippet = snippet
        self.bodyText = bodyText
        self.bodyHTML = bodyHTML
        self.bodyState = bodyState ?? ((bodyText != nil || bodyHTML != nil) ? .full : .metadataOnly)
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
        self.providerHistoryID = providerHistoryID
        self.parseIssues = parseIssues
    }

    public var from: EmailAddress { EmailAddress(name: fromName, address: fromAddress) }
    public var to: [EmailAddress] { Self.decode(toJSON) }
    public var cc: [EmailAddress] { Self.decode(ccJSON) }

    /// The deterministic local ID of a provider message.
    public static func id(accountID: String, providerMessageID: String) -> String {
        StableID.make(accountID, providerMessageID)
    }

    private static func decode(_ json: String) -> [EmailAddress] {
        // Written only by `encode` below; an undecodable value would mean a corrupted row, shown as no recipients.
        (try? JSONDecoder().decode([EmailAddress].self, from: Data(json.utf8))) ?? []
    }

    public var summary: MessageSummary {
        MessageSummary(id: id, threadID: threadId, from: from, subject: subject, snippet: snippet, date: date,
                       isRead: isRead, isFlagged: isFlagged, hasAttachments: hasAttachments)
    }

    private static func encode(_ addresses: [EmailAddress]) -> String {
        // Encoding an array of a Codable struct with only String fields cannot fail.
        (try? String(decoding: JSONEncoder().encode(addresses), as: UTF8.self)) ?? "[]"
    }
}

public struct MessageFolderRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "messageFolder"
    public var messageId: String
    public var folderId: String

    public init(messageId: String, folderId: String) {
        self.messageId = messageId
        self.folderId = folderId
    }
}

public struct AttachmentRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "attachment"
    public var id: String
    public var messageId: String
    public var providerAttachmentID: String
    public var filename: String
    public var mimeType: String
    public var byteCount: Int
    public var downloadedAt: Date?

    public init(messageId: String, providerAttachmentID: String, filename: String, mimeType: String, byteCount: Int) {
        self.id = StableID.make(messageId, providerAttachmentID)
        self.messageId = messageId
        self.providerAttachmentID = providerAttachmentID
        self.filename = filename
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.downloadedAt = nil
    }
}

public struct AISummaryRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "aiSummary"
    public enum TargetKind: String, Codable, Sendable { case message, thread, newsletterDigest }

    public var id: String
    public var targetKind: TargetKind
    public var targetID: String
    public var content: String
    public var providerKind: AIProviderKind
    public var modelID: String
    public var locality: ProcessingLocality
    public var createdAt: Date

    public init(targetKind: TargetKind, targetID: String, content: String, providerKind: AIProviderKind,
                modelID: String, createdAt: Date) {
        self.id = StableID.make(targetKind.rawValue, targetID)
        self.targetKind = targetKind
        self.targetID = targetID
        self.content = content
        self.providerKind = providerKind
        self.modelID = modelID
        self.locality = providerKind.locality
        self.createdAt = createdAt
    }
}

/// Sync cursor and bookkeeping for one account and scope (for Gmail: the mailbox-wide `historyId`).
public struct SyncStateRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncState"
    public var accountId: String
    public var scope: String
    public var cursor: String?
    public var lastFullSyncAt: Date?
    public var lastIncrementalSyncAt: Date?
    public var lastErrorDescription: String?

    public init(accountId: String, scope: String, cursor: String? = nil, lastFullSyncAt: Date? = nil,
                lastIncrementalSyncAt: Date? = nil, lastErrorDescription: String? = nil) {
        self.accountId = accountId
        self.scope = scope
        self.cursor = cursor
        self.lastFullSyncAt = lastFullSyncAt
        self.lastIncrementalSyncAt = lastIncrementalSyncAt
        self.lastErrorDescription = lastErrorDescription
    }
}

/// Deterministic IDs derived from provider identifiers, so re-syncing the same item updates rather than duplicates it.
/// Each part is percent-encoded, so the ":" separator can never appear inside a part.
public enum StableID {
    public static func make(_ parts: String...) -> String {
        parts.map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }.joined(separator: ":")
    }
}
