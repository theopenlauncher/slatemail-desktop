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
        self.id = StableID.make(accountId, providerFolderID)
        self.accountId = accountId
        self.providerFolderID = providerFolderID
        self.name = name
        self.kind = kind
        self.unreadCount = unreadCount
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

    public init(
        accountId: String, threadId: String, providerMessageID: String, rfc822MessageID: String? = nil,
        from: EmailAddress, to: [EmailAddress] = [], cc: [EmailAddress] = [], date: Date, subject: String,
        snippet: String, bodyText: String? = nil, bodyHTML: String? = nil, isRead: Bool = false,
        isFlagged: Bool = false, hasAttachments: Bool = false, providerHistoryID: String? = nil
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
        self.bodyState = (bodyText != nil || bodyHTML != nil) ? .full : .metadataOnly
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
        self.providerHistoryID = providerHistoryID
    }

    public var from: EmailAddress { EmailAddress(name: fromName, address: fromAddress) }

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

/// Deterministic IDs derived from provider identifiers, so re-syncing the same item updates rather than duplicates it.
/// Each part is percent-encoded, so the ":" separator can never appear inside a part.
enum StableID {
    static func make(_ parts: String...) -> String {
        parts.map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }.joined(separator: ":")
    }
}
