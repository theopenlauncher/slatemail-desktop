import Foundation
import GRDB
import Testing
import SlateMailDomain
@testable import SlateMailPersistence

@Suite("Mail sync storage")
struct MailSyncStoreTests {
    @Test func v2MigrationUpgradesV1DatabasesKeepingMail() throws {
        let queue = try DatabaseQueue()
        try Schema.migrator().migrate(queue, upTo: "v1-initial")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO account (id, provider, emailAddress, createdAt) VALUES ('a', 'gmail', 'me@example.com', '2025-01-01')")
            try db.execute(sql: "INSERT INTO thread (id, accountId, providerThreadID, lastMessageAt) VALUES ('t', 'a', 't', '2025-01-01')")
            try db.execute(sql: """
                INSERT INTO message (id, accountId, threadId, providerMessageID, fromAddress, date)
                VALUES ('m', 'a', 't', 'p', 'x@example.com', '2025-01-01')
                """)
        }
        try Schema.migrator().migrate(queue)
        let (columns, indexes, count) = try queue.read { db in
            (try db.columns(in: "message").map(\.name), try db.indexes(on: "messageFolder").map(\.name),
             try Int.fetchOne(db, sql: "SELECT count(*) FROM message"))
        }
        #expect(columns.contains("parseIssues"))
        #expect(indexes.contains("messageFolder_folderId"))
        #expect(count == 1)
    }

    @Test func syncStateRoundTripsAndCascadesWithAccount() throws {
        let database = try AppDatabase.inMemory()
        let store = MailStore(database: database)
        let states = SyncStateStore(database: database)
        try store.save(AccountRecord(id: "a", provider: .gmail, emailAddress: "me@example.com", displayName: nil, createdAt: .now))
        try states.save(SyncStateRecord(accountId: "a", scope: "mailbox", cursor: "123", lastErrorDescription: "x"))
        #expect(try states.state(accountID: "a", scope: "mailbox")?.cursor == "123")

        try store.deleteAccount(id: "a")
        #expect(try states.state(accountID: "a", scope: "mailbox") == nil)
    }

    @Test func replacingFoldersRemovesDeletedLabelsButKeepsMessages() throws {
        let database = try AppDatabase.inMemory()
        let store = MailStore(database: database)
        try store.save(AccountRecord(id: "a", provider: .gmail, emailAddress: "me@example.com", displayName: nil, createdAt: .now))
        let inbox = FolderRecord(accountId: "a", providerFolderID: "INBOX", name: "Inbox", kind: .inbox)
        let label = FolderRecord(accountId: "a", providerFolderID: "Label_1", name: "Receipts", kind: .label)
        try store.replaceFolders([inbox, label], accountID: "a")
        let thread = ThreadRecord(accountId: "a", providerThreadID: "t", subject: "s", lastMessageAt: .now)
        let message = MessageRecord(accountId: "a", threadId: thread.id, providerMessageID: "p",
                                    from: EmailAddress(address: "x@example.com"), date: .now, subject: "s", snippet: "")
        try store.upsertSynced([SyncedMessage(record: message, folderIDs: [inbox.id, label.id], attachments: nil)], threads: [thread])

        try store.replaceFolders([inbox], accountID: "a")
        #expect(try store.folders(accountID: "a").map(\.name) == ["Inbox"])
        #expect(try store.folderIDs(messageID: message.id) == [inbox.id])
        #expect(try store.message(id: message.id) != nil)
    }

    @Test func threadDateOnlyMovesForward() throws {
        let database = try AppDatabase.inMemory()
        let store = MailStore(database: database)
        try store.save(AccountRecord(id: "a", provider: .gmail, emailAddress: "me@example.com", displayName: nil, createdAt: .now))
        let newer = ThreadRecord(accountId: "a", providerThreadID: "t", subject: "Re: new", lastMessageAt: Date(timeIntervalSince1970: 200))
        let older = ThreadRecord(accountId: "a", providerThreadID: "t", subject: "old", lastMessageAt: Date(timeIntervalSince1970: 100))
        try store.upsertSynced([], threads: [newer])
        try store.upsertSynced([], threads: [older])
        let stored = try database.writer.read { try ThreadRecord.fetchOne($0, key: newer.id) }
        #expect(stored?.lastMessageAt == Date(timeIntervalSince1970: 200))
        #expect(stored?.subject == "Re: new")
    }
}
