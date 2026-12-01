import Foundation
import GRDB
import Testing
import SlateMailDomain
import SlateMailSecurity
@testable import SlateMailPersistence

private func temporaryLocation() -> AppDatabase.Location {
    AppDatabase.Location(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("slatemail-db-tests-\(UUID().uuidString)", isDirectory: true))
}

private func cleanUp(_ location: AppDatabase.Location) {
    try? FileManager.default.removeItem(at: location.directory)  // Best-effort temp cleanup.
}

private let account = AccountRecord(id: "acct", provider: .gmail, emailAddress: "me@example.com",
                                    displayName: "Me", createdAt: Date(timeIntervalSince1970: 0))

private func seed(_ store: MailStore, bodies: [String: String] = [:]) throws -> (ThreadRecord, [MessageRecord]) {
    try store.save(account)
    let inbox = FolderRecord(accountId: "acct", providerFolderID: "INBOX", name: "Inbox", kind: .inbox)
    try store.save([inbox])
    let thread = ThreadRecord(accountId: "acct", providerThreadID: "t1", subject: "Contract", lastMessageAt: .now)
    let messages = [
        MessageRecord(accountId: "acct", threadId: thread.id, providerMessageID: "p1",
                      from: EmailAddress(name: "Priya", address: "priya@example.com"),
                      date: Date(timeIntervalSince1970: 100), subject: "Vendor contract sign-off",
                      snippet: "Legal finished the review", bodyText: bodies["p1"]),
        MessageRecord(accountId: "acct", threadId: thread.id, providerMessageID: "p2",
                      from: EmailAddress(address: "marcus@example.com"),
                      date: Date(timeIntervalSince1970: 200), subject: "Design review moved",
                      snippet: "Friday at 2pm", bodyText: bodies["p2"]),
    ]
    try store.save(threads: [thread], messages: messages,
                   folderIDsByMessageID: Dictionary(uniqueKeysWithValues: messages.map { ($0.id, [inbox.id]) }))
    return (thread, messages)
}

@Suite("Encrypted database")
struct EncryptionTests {
    @Test func fileOnDiskIsEncrypted() throws {
        let location = temporaryLocation()
        defer { cleanUp(location) }
        let keys = DatabaseKeyProvider(store: InMemorySecretStore())
        let database = try AppDatabase.open(at: location, keyProvider: keys)
        _ = try seed(MailStore(database: database), bodies: ["p1": "UNIQUE-PLAINTEXT-MARKER"])
        try (database.writer as? DatabasePool)?.close()

        let bytes = try Data(contentsOf: location.databaseURL)
        #expect(!bytes.starts(with: Data("SQLite format 3".utf8)))
        #expect(bytes.range(of: Data("UNIQUE-PLAINTEXT-MARKER".utf8)) == nil)
        #expect(bytes.range(of: Data("priya@example.com".utf8)) == nil)
    }

    @Test func reopensWithSameKey() throws {
        let location = temporaryLocation()
        defer { cleanUp(location) }
        let keys = DatabaseKeyProvider(store: InMemorySecretStore())
        do {
            let database = try AppDatabase.open(at: location, keyProvider: keys)
            _ = try seed(MailStore(database: database))
            try (database.writer as? DatabasePool)?.close()
        }
        let reopened = try AppDatabase.open(at: location, keyProvider: keys)
        #expect(try MailStore(database: reopened).messageSummaries().count == 2)
    }

    @Test func wrongKeyIsReportedAsUndecryptable() throws {
        let location = temporaryLocation()
        defer { cleanUp(location) }
        do {
            let database = try AppDatabase.open(at: location, keyProvider: DatabaseKeyProvider(store: InMemorySecretStore()))
            _ = try seed(MailStore(database: database))
            try (database.writer as? DatabasePool)?.close()
        }
        let otherStore = InMemorySecretStore()
        try otherStore.set(DatabaseKey.generate().rawValue, for: DatabaseKeyProvider.keychainKey)
        #expect(throws: AppDatabaseError.cannotDecrypt) {
            try AppDatabase.open(at: location, keyProvider: DatabaseKeyProvider(store: otherStore))
        }
    }

    @Test func missingKeyForExistingDatabaseIsDetected() throws {
        let location = temporaryLocation()
        defer { cleanUp(location) }
        do {
            let database = try AppDatabase.open(at: location, keyProvider: DatabaseKeyProvider(store: InMemorySecretStore()))
            try (database.writer as? DatabasePool)?.close()
        }
        #expect(throws: AppDatabaseError.keyMissingForExistingDatabase) {
            try AppDatabase.open(at: location, keyProvider: DatabaseKeyProvider(store: InMemorySecretStore()))
        }
    }

    @Test func eraseAllRemovesFilesAndKey() throws {
        let location = temporaryLocation()
        defer { cleanUp(location) }
        let store = InMemorySecretStore()
        let keys = DatabaseKeyProvider(store: store)
        let database = try AppDatabase.open(at: location, keyProvider: keys)
        _ = try seed(MailStore(database: database))
        try LocalDataManager.eraseAll(location: location, database: database, keyProvider: keys)
        #expect(!FileManager.default.fileExists(atPath: location.directory.path))
        #expect(try !keys.hasKey())
        // A fresh start works afterwards.
        let fresh = try AppDatabase.open(at: location, keyProvider: keys)
        #expect(try MailStore(database: fresh).messageSummaries().isEmpty)
    }

    @Test func directoryIsExcludedFromBackup() throws {
        let location = temporaryLocation()
        defer { cleanUp(location) }
        _ = try AppDatabase.open(at: location, keyProvider: DatabaseKeyProvider(store: InMemorySecretStore()))
        let values = try location.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }
}

@Suite("MailStore")
struct MailStoreTests {
    @Test func migrationsCreateEveryTable() throws {
        let database = try AppDatabase.inMemory()
        let tables = try database.writer.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") }
        for table in ["account", "folder", "thread", "message", "messageFolder", "messageFts", "attachment",
                      "aiSummary", "task", "deadline", "eventMention", "followUp", "briefing",
                      "aiProviderConfig", "syncState"] {
            #expect(tables.contains(table), "missing table \(table)")
        }
    }

    @Test func resyncUpdatesInsteadOfDuplicating() throws {
        let store = MailStore(database: try AppDatabase.inMemory())
        let (thread, messages) = try seed(store)
        var changed = messages[0]
        changed.isRead = true
        try store.save(threads: [thread], messages: [changed])
        let summaries = try store.messageSummaries()
        #expect(summaries.count == 2)
        #expect(summaries.first { $0.id == changed.id }?.isRead == true)
    }

    @Test func listsNewestFirstAndFiltersByFolder() throws {
        let store = MailStore(database: try AppDatabase.inMemory())
        _ = try seed(store)
        let inboxID = FolderRecord(accountId: "acct", providerFolderID: "INBOX", name: "", kind: .inbox).id
        #expect(try store.messageSummaries(folderID: inboxID).map(\.subject) == ["Design review moved", "Vendor contract sign-off"])
        #expect(try store.messageSummaries(folderID: "nope").isEmpty)
    }

    @Test func fullTextSearchFindsBodyAndPrefixes() throws {
        let store = MailStore(database: try AppDatabase.inMemory())
        _ = try seed(store, bodies: ["p1": "Net 45 payment terms with an early-payment discount"])
        #expect(try store.search("payment").map(\.subject) == ["Vendor contract sign-off"])
        #expect(try store.search("contr").map(\.subject) == ["Vendor contract sign-off"])
        #expect(try store.search("friday").map(\.subject) == ["Design review moved"])
        #expect(try store.search("   ").isEmpty)
        #expect(try store.search("nonexistentword").isEmpty)
    }

    @Test func searchIndexFollowsUpdatesAndDeletes() throws {
        let store = MailStore(database: try AppDatabase.inMemory())
        let (thread, messages) = try seed(store)
        var renamed = messages[1]
        renamed.subject = "Offsite planning"
        try store.save(threads: [thread], messages: [renamed])
        #expect(try store.search("offsite").count == 1)
        #expect(try store.search("design").isEmpty)
        try store.deleteMessages(accountID: "acct", providerMessageIDs: ["p2"])
        #expect(try store.search("offsite").isEmpty)
    }

    @Test func deletingAccountCascades() throws {
        let database = try AppDatabase.inMemory()
        let store = MailStore(database: database)
        _ = try seed(store)
        _ = try database.writer.write { try AccountRecord.deleteAll($0) }
        #expect(try store.messageSummaries().isEmpty)
        #expect(try LocalDataManager(database: database).statistics() == .empty)
    }
}

@Suite("AI data")
struct AIDataTests {
    @Test func deleteAllRemovesAIDataButKeepsMail() throws {
        let database = try AppDatabase.inMemory()
        let mail = MailStore(database: database)
        let (_, messages) = try seed(mail)
        let ai = AIDataStore(database: database)
        try ai.save(AISummaryRecord(targetKind: .message, targetID: messages[0].id, content: "Needs sign-off",
                                    providerKind: .jan, modelID: "llama", createdAt: .now))
        #expect(try ai.summary(for: .message, targetID: messages[0].id)?.locality == .onDevice)
        #expect(try LocalDataManager(database: database).statistics().aiItemCount == 1)

        try ai.deleteAll()
        let stats = try LocalDataManager(database: database).statistics()
        #expect(stats.aiItemCount == 0)
        #expect(stats.messageCount == 2)
    }

    @Test func onlyOneProviderCanBeSelected() throws {
        let database = try AppDatabase.inMemory()
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO aiProviderConfig (id, kind, isSelected, createdAt) VALUES ('a', 'jan', 1, 0)")
        }
        #expect(throws: DatabaseError.self) {
            try database.writer.write { db in
                try db.execute(sql: "INSERT INTO aiProviderConfig (id, kind, isSelected, createdAt) VALUES ('b', 'ollama', 1, 0)")
            }
        }
    }
}
