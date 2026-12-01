import Foundation
import GRDB
import SlateMailDomain

/// A message as delivered by a sync pass, with its folder memberships and (for full fetches) attachments.
public struct SyncedMessage: Sendable {
    public var record: MessageRecord
    /// Local folder IDs (`FolderRecord.id`) the message belongs to. Replaces existing memberships.
    public var folderIDs: [String]
    /// Attachment metadata. `nil` when unknown (metadata-only fetch), which leaves stored attachments untouched.
    public var attachments: [AttachmentRecord]?

    public init(record: MessageRecord, folderIDs: [String], attachments: [AttachmentRecord]?) {
        self.record = record
        self.folderIDs = folderIDs
        self.attachments = attachments
    }
}

/// A label/flag change reported by the provider for one message.
public struct MessageStateChange: Sendable, Equatable {
    public var providerMessageID: String
    public var addedFolderIDs: [String]
    public var removedFolderIDs: [String]
    public var isRead: Bool?
    public var isFlagged: Bool?

    public init(providerMessageID: String, addedFolderIDs: [String] = [], removedFolderIDs: [String] = [],
                isRead: Bool? = nil, isFlagged: Bool? = nil) {
        self.providerMessageID = providerMessageID
        self.addedFolderIDs = addedFolderIDs
        self.removedFolderIDs = removedFolderIDs
        self.isRead = isRead
        self.isFlagged = isFlagged
    }
}

extension MailStore {
    // MARK: Sync writes

    /// Upserts synced messages, merging with what is already stored:
    /// - a metadata-only fetch never erases a body, attachments or parse notes from an earlier full fetch;
    /// - a thread's `lastMessageAt` only moves forward;
    /// - folder memberships are replaced with the provider's current set, creating placeholder folders for
    ///   labels not seen yet (renamed on the next folder sync) so foreign keys always hold.
    public func upsertSynced(_ messages: [SyncedMessage], threads: [ThreadRecord]) throws {
        try writer.write { db in
            for thread in threads {
                if var existing = try ThreadRecord.fetchOne(db, key: thread.id) {
                    if thread.lastMessageAt > existing.lastMessageAt {
                        existing.lastMessageAt = thread.lastMessageAt
                        existing.subject = thread.subject
                    }
                    try existing.update(db)
                } else {
                    try thread.insert(db)
                }
            }
            for synced in messages {
                var record = synced.record
                if record.bodyState == .metadataOnly, let existing = try MessageRecord.fetchOne(db, key: record.id),
                   existing.bodyState == .full {
                    record.bodyText = existing.bodyText
                    record.bodyHTML = existing.bodyHTML
                    record.bodyState = .full
                    record.hasAttachments = existing.hasAttachments
                    record.parseIssues = existing.parseIssues
                }
                try record.upsert(db)

                try MessageFolderRecord.filter(Column("messageId") == record.id).deleteAll(db)
                for folderID in Set(synced.folderIDs) {
                    try Self.ensureFolderExists(db, folderID: folderID, accountID: record.accountId)
                    try MessageFolderRecord(messageId: record.id, folderId: folderID).insert(db)
                }

                if let attachments = synced.attachments {
                    let keep = Set(attachments.map(\.id))
                    let stale = try AttachmentRecord.filter(Column("messageId") == record.id).fetchAll(db)
                        .filter { !keep.contains($0.id) }
                    for attachment in stale { try attachment.delete(db) }
                    for var attachment in attachments {
                        // Keep the download marker of an attachment that is already in the encrypted store.
                        if let existing = try AttachmentRecord.fetchOne(db, key: attachment.id) {
                            attachment.downloadedAt = existing.downloadedAt
                        }
                        try attachment.upsert(db)
                    }
                }
            }
        }
    }

    /// Applies a label/flag change to a stored message. Returns `false` if the message isn't stored locally,
    /// so the caller can fetch it instead.
    @discardableResult
    public func apply(_ change: MessageStateChange, accountID: String) throws -> Bool {
        try writer.write { db in
            let messageID = MessageRecord.id(accountID: accountID, providerMessageID: change.providerMessageID)
            guard var message = try MessageRecord.fetchOne(db, key: messageID) else { return false }
            if let isRead = change.isRead { message.isRead = isRead }
            if let isFlagged = change.isFlagged { message.isFlagged = isFlagged }
            try message.update(db)
            for folderID in change.removedFolderIDs {
                try MessageFolderRecord.deleteOne(db, key: ["messageId": messageID, "folderId": folderID])
            }
            for folderID in change.addedFolderIDs {
                try Self.ensureFolderExists(db, folderID: folderID, accountID: accountID)
                try MessageFolderRecord(messageId: messageID, folderId: folderID).insert(db, onConflict: .ignore)
            }
            return true
        }
    }

    /// Replaces the account's folders with the provider's current list. Folders that no longer exist are removed
    /// (their memberships cascade; the messages themselves stay).
    public func replaceFolders(_ folders: [FolderRecord], accountID: String) throws {
        try writer.write { db in
            let keep = Set(folders.map(\.id))
            let existing = try FolderRecord.filter(Column("accountId") == accountID).fetchAll(db)
            for folder in existing where !keep.contains(folder.id) { try folder.delete(db) }
            for folder in folders { try folder.upsert(db) }
        }
    }

    /// Records a downloaded attachment.
    public func markAttachmentDownloaded(id: String, at date: Date) throws {
        try writer.write { db in
            guard var attachment = try AttachmentRecord.fetchOne(db, key: id) else { return }
            attachment.downloadedAt = date
            try attachment.update(db)
        }
    }

    /// Deletes an account and everything cascading from it (folders, threads, messages, attachments metadata, sync state).
    public func deleteAccount(id: String) throws {
        _ = try writer.write { db in try AccountRecord.deleteOne(db, key: id) }
    }

    // MARK: Sync reads

    /// Which of the given provider message IDs are stored locally.
    public func storedProviderMessageIDs(accountID: String, among providerIDs: [String]) throws -> Set<String> {
        guard !providerIDs.isEmpty else { return [] }
        return try writer.read { db in
            var found = Set<String>()
            // Chunk to stay under SQLite's bound-parameter limit.
            for chunk in providerIDs.chunked(into: 500) {
                let ids = try String.fetchAll(db, MessageRecord
                    .select(Column("providerMessageID"))
                    .filter(Column("accountId") == accountID && chunk.contains(Column("providerMessageID"))))
                found.formUnion(ids)
            }
            return found
        }
    }

    /// Provider IDs of stored messages dated on or after `date`.
    public func providerMessageIDs(accountID: String, since date: Date) throws -> Set<String> {
        try writer.read { db in
            Set(try String.fetchAll(db, MessageRecord
                .select(Column("providerMessageID"))
                .filter(Column("accountId") == accountID && Column("date") >= date)))
        }
    }

    public func folders(accountID: String) throws -> [FolderRecord] {
        try writer.read { try FolderRecord.filter(Column("accountId") == accountID).order(Column("name")).fetchAll($0) }
    }

    /// Most recent messages in any of the given folders.
    public func messageSummaries(inAnyOf folderIDs: [String], before: Date? = nil, limit: Int = 500) throws -> [MessageSummary] {
        guard !folderIDs.isEmpty else { return [] }
        return try writer.read { db in
            var request = MessageRecord
                .filter(sql: "id IN (SELECT messageId FROM messageFolder WHERE folderId IN \(Self.placeholders(folderIDs.count)))",
                        arguments: StatementArguments(folderIDs))
                .order(Column("date").desc)
                .limit(limit)
            if let before { request = request.filter(Column("date") < before) }
            return try request.fetchAll(db).map(\.summary)
        }
    }

    /// Unread messages stored locally in any of the given folders.
    public func unreadCount(inAnyOf folderIDs: [String]) throws -> Int {
        guard !folderIDs.isEmpty else { return 0 }
        return try writer.read { db in
            try Int.fetchOne(db, sql: """
                SELECT count(*) FROM message WHERE isRead = 0
                AND id IN (SELECT messageId FROM messageFolder WHERE folderId IN \(Self.placeholders(folderIDs.count)))
                """, arguments: StatementArguments(folderIDs)) ?? 0
        }
    }

    /// The oldest stored message date in any of the given folders, used to page older mail in.
    public func oldestMessageDate(inAnyOf folderIDs: [String]) throws -> Date? {
        guard !folderIDs.isEmpty else { return nil }
        return try writer.read { db in
            try Date.fetchOne(db, sql: """
                SELECT min(date) FROM message
                WHERE id IN (SELECT messageId FROM messageFolder WHERE folderId IN \(Self.placeholders(folderIDs.count)))
                """, arguments: StatementArguments(folderIDs))
        }
    }

    public func attachments(messageID: String) throws -> [AttachmentRecord] {
        try writer.read { try AttachmentRecord.filter(Column("messageId") == messageID).order(Column("filename")).fetchAll($0) }
    }

    public func attachment(id: String) throws -> AttachmentRecord? {
        try writer.read { try AttachmentRecord.fetchOne($0, key: id) }
    }

    public func folderIDs(messageID: String) throws -> [String] {
        try writer.read { try String.fetchAll($0, MessageFolderRecord.select(Column("folderId")).filter(Column("messageId") == messageID)) }
    }

    // MARK: Helpers

    private static func ensureFolderExists(_ db: Database, folderID: String, accountID: String) throws {
        guard try FolderRecord.fetchOne(db, key: folderID) == nil else { return }
        // Placeholder for a label we haven't listed yet. The provider ID is the last StableID component.
        let providerID = folderID.split(separator: ":").last.map(String.init)?.removingPercentEncoding ?? folderID
        try FolderRecord(accountId: accountID, providerFolderID: providerID, name: providerID, kind: .label).insert(db)
    }

    private static func placeholders(_ count: Int) -> String {
        "(" + Array(repeating: "?", count: count).joined(separator: ",") + ")"
    }
}

/// Cursor persistence for the sync engine.
public struct SyncStateStore: Sendable {
    private let writer: any DatabaseWriter

    public init(database: AppDatabase) {
        self.writer = database.writer
    }

    public func state(accountID: String, scope: String) throws -> SyncStateRecord? {
        try writer.read { try SyncStateRecord.fetchOne($0, key: ["accountId": accountID, "scope": scope]) }
    }

    public func save(_ state: SyncStateRecord) throws {
        try writer.write { try state.upsert($0) }
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
