import Foundation
import GRDB
import SlateMailDomain

/// Reads and writes synchronised mail. Used by the sync engine (Milestone 3) and the mail UI.
public struct MailStore: Sendable {
    let writer: any DatabaseWriter

    public init(database: AppDatabase) {
        self.writer = database.writer
    }

    // MARK: Writes (sync)

    public func save(_ account: AccountRecord) throws {
        try writer.write { try account.upsert($0) }
    }

    public func save(_ folders: [FolderRecord]) throws {
        try writer.write { db in
            for folder in folders { try folder.upsert(db) }
        }
    }

    /// Inserts or updates threads and messages in one transaction. Re-syncing a message never duplicates it.
    public func save(threads: [ThreadRecord], messages: [MessageRecord], folderIDsByMessageID: [String: [String]] = [:]) throws {
        try writer.write { db in
            for thread in threads { try thread.upsert(db) }
            for message in messages {
                try message.upsert(db)
                if let folderIDs = folderIDsByMessageID[message.id] {
                    try MessageFolderRecord.filter(Column("messageId") == message.id).deleteAll(db)
                    for folderID in folderIDs {
                        try MessageFolderRecord(messageId: message.id, folderId: folderID).insert(db)
                    }
                }
            }
        }
    }

    /// Removes messages deleted on the server. Attachments metadata and AI rows tied to them cascade.
    public func deleteMessages(accountID: String, providerMessageIDs: [String]) throws {
        let ids = providerMessageIDs.map { StableID.make(accountID, $0) }
        _ = try writer.write { db in
            try MessageRecord.deleteAll(db, keys: ids)
        }
    }

    public func save(_ attachments: [AttachmentRecord]) throws {
        try writer.write { db in
            for attachment in attachments { try attachment.upsert(db) }
        }
    }

    // MARK: Reads

    public func accounts() throws -> [AccountRecord] {
        try writer.read { try AccountRecord.order(Column("createdAt")).fetchAll($0) }
    }

    /// Most recent messages, optionally limited to one folder.
    public func messageSummaries(folderID: String? = nil, limit: Int = 200) throws -> [MessageSummary] {
        try writer.read { db in
            var request = MessageRecord.order(Column("date").desc).limit(limit)
            if let folderID {
                request = request.filter(sql: "id IN (SELECT messageId FROM messageFolder WHERE folderId = ?)",
                                         arguments: [folderID])
            }
            return try request.fetchAll(db).map(\.summary)
        }
    }

    public func message(id: String) throws -> MessageRecord? {
        try writer.read { try MessageRecord.fetchOne($0, key: id) }
    }

    /// Messages with the given IDs, in the order requested. Unknown IDs are skipped.
    public func messages(ids: [String]) throws -> [MessageRecord] {
        let found = try writer.read { try MessageRecord.fetchAll($0, keys: ids) }
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Every stored message of a thread, oldest first.
    public func messages(threadID: String) throws -> [MessageRecord] {
        try writer.read { db in
            try MessageRecord.filter(Column("threadId") == threadID).order(Column("date")).fetchAll(db)
        }
    }

    /// Full-text search returning message IDs, best match first. Empty for queries with no searchable words.
    public func searchMessageIDs(_ text: String, limit: Int = 100) throws -> [String] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT message.id FROM message
                JOIN messageFts ON messageFts.rowid = message.rowid AND messageFts MATCH ?
                ORDER BY bm25(messageFts), message.date DESC
                LIMIT ?
                """, arguments: [pattern, limit])
        }
    }

    /// Full-text search over subject, sender, snippet and body. Each word matches as a prefix.
    /// Returns an empty array for queries with no searchable words.
    public func search(_ text: String, limit: Int = 100) throws -> [MessageSummary] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try writer.read { db in
            try MessageRecord.fetchAll(db, sql: """
                SELECT message.* FROM message
                JOIN messageFts ON messageFts.rowid = message.rowid AND messageFts MATCH ?
                ORDER BY bm25(messageFts), message.date DESC
                LIMIT ?
                """, arguments: [pattern, limit]).map(\.summary)
        }
    }
}
