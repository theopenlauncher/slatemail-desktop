import Foundation
import GRDB
import SlateMailDomain
import SlateMailSecurity

/// Counts of what is stored locally, for the Privacy screen.
public struct StorageStatistics: Equatable, Sendable {
    public var accountCount: Int
    public var messageCount: Int
    public var downloadedAttachmentCount: Int
    public var aiItemCount: Int

    public static let empty = StorageStatistics(accountCount: 0, messageCount: 0, downloadedAttachmentCount: 0, aiItemCount: 0)

    public var storesEmail: Bool { messageCount > 0 }
}

/// AI-derived data: summaries now, tasks/briefings as later milestones add their writers.
public struct AIDataStore: Sendable {
    private let writer: any DatabaseWriter

    public init(database: AppDatabase) {
        self.writer = database.writer
    }

    public func save(_ summary: AISummaryRecord) throws {
        try writer.write { try summary.upsert($0) }
    }

    public func summary(for kind: AISummaryRecord.TargetKind, targetID: String) throws -> AISummaryRecord? {
        try writer.read { db in
            try AISummaryRecord
                .filter(Column("targetKind") == kind.rawValue && Column("targetID") == targetID)
                .fetchOne(db)
        }
    }

    /// Deletes every AI-generated row (summaries, tasks, deadlines, events, follow-ups, briefings). Email is untouched.
    public func deleteAll() throws {
        try writer.write { db in
            for table in Schema.aiDerivedTables {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }
}

/// Statistics and destructive data controls.
public struct LocalDataManager: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    public func statistics() throws -> StorageStatistics {
        try database.writer.read { db in
            let aiCount = try Schema.aiDerivedTables.reduce(0) { total, table in
                total + (try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") ?? 0)
            }
            return StorageStatistics(
                accountCount: try AccountRecord.fetchCount(db),
                messageCount: try MessageRecord.fetchCount(db),
                downloadedAttachmentCount: try AttachmentRecord.filter(Column("downloadedAt") != nil).fetchCount(db),
                aiItemCount: aiCount)
        }
    }

    /// Permanently erases all local data: database, attachments and the encryption key.
    ///
    /// The `AppDatabase` must not be used afterwards. Email remains on the provider's servers; nothing remote is touched.
    public static func eraseAll(location: AppDatabase.Location, database: AppDatabase?, keyProvider: DatabaseKeyProvider) throws {
        if let pool = database?.writer as? DatabasePool {
            try pool.close()
        }
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: location.directory.path) {
            try fileManager.removeItem(at: location.directory)
        }
        // Destroy the key last: if file deletion failed, the remaining files stay readable rather than orphaned.
        try keyProvider.destroyKey()
    }
}
