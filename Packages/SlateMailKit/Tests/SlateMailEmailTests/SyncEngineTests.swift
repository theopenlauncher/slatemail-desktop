import CryptoKit
import Foundation
import Testing
import SlateMailDomain
import SlateMailPersistence
import SlateMailSecurity
@testable import SlateMailEmail

/// An in-memory mailbox behaving like a provider: messages, folders, a change log and failure injection.
actor FakeProvider: MailProvider {
    nonisolated let kind: EmailProviderKind = .gmail

    var folders: [RemoteFolder] = [
        RemoteFolder(id: "INBOX", name: "Inbox", role: .inbox),
        RemoteFolder(id: "IMPORTANT", name: "Important", role: .label),
        RemoteFolder(id: "CATEGORY_PROMOTIONS", name: "Promotions", role: .label),
    ]
    var messages: [String: RemoteMessage] = [:]
    var cursor = "100"
    var changeLog: [MailChange] = []
    var cursorExpired = false
    var vanishedOnFetch: Set<String> = []
    var failNextFetchWith: MailProviderError?
    var attachments: [String: Data] = [:]
    private(set) var fetchLog: [(String, MessageDetailLevel)] = []
    private(set) var attachmentFetches = 0

    func add(_ message: RemoteMessage) { messages[message.id] = message }
    func remove(_ id: String) { messages[id] = nil }
    func setCursor(_ value: String) { cursor = value }
    func setChanges(_ changes: [MailChange]) { changeLog = changes }
    func expireCursor() { cursorExpired = true }
    func vanish(_ id: String) { vanishedOnFetch.insert(id) }
    func failNextFetch(_ error: MailProviderError) { failNextFetchWith = error }
    func setAttachment(_ data: Data, id: String) { attachments[id] = data }
    func fullFetches() -> [String] { fetchLog.filter { $0.1 == .full }.map(\.0) }
    func metadataFetches() -> [String] { fetchLog.filter { $0.1 == .metadata }.map(\.0) }
    func resetLog() { fetchLog = [] }

    func profile() async throws(MailProviderError) -> RemoteProfile {
        RemoteProfile(emailAddress: "me@example.com", cursor: cursor)
    }

    func listFolders() async throws(MailProviderError) -> [RemoteFolder] { folders }

    func listMessageIDs(_ query: MessageListQuery, pageToken: String?) async throws(MailProviderError) -> MessageIDPage {
        let matching = messages.values
            .filter { message in
                (query.receivedAfter.map { message.date >= $0 } ?? true)
                    && (query.receivedBefore.map { message.date < $0 } ?? true)
                    && (query.folderIDs.isEmpty || !Set(query.folderIDs).isDisjoint(with: message.folderIDs))
            }
            .sorted { $0.date > $1.date }
            .map(\.id)
        let start = Int(pageToken ?? "0") ?? 0
        let end = min(matching.count, start + query.pageSize)
        return MessageIDPage(ids: Array(matching[start..<end]), nextPageToken: end < matching.count ? String(end) : nil)
    }

    func fetchMessage(id: String, detail: MessageDetailLevel) async throws(MailProviderError) -> RemoteMessage {
        fetchLog.append((id, detail))
        if let error = failNextFetchWith {
            failNextFetchWith = nil
            throw error
        }
        guard !vanishedOnFetch.contains(id), var message = messages[id] else { throw .notFound }
        if detail == .metadata { message.body = nil }
        return message
    }

    func changes(since cursor: String, pageToken: String?) async throws(MailProviderError) -> ChangePage {
        if cursorExpired { throw .cursorExpired }
        // Two pages, to exercise pagination.
        let half = changeLog.count / 2
        if pageToken == nil, half > 0 {
            return ChangePage(changes: Array(changeLog.prefix(half)), nextPageToken: "p2", cursor: self.cursor)
        }
        return ChangePage(changes: Array(changeLog.dropFirst(pageToken == nil ? 0 : half)), nextPageToken: nil, cursor: self.cursor)
    }

    func fetchAttachment(messageID: String, attachmentID: String) async throws(MailProviderError) -> Data {
        attachmentFetches += 1
        guard let data = attachments[attachmentID] else { throw .notFound }
        return data
    }
}

func remoteMessage(_ id: String, daysAgo: Double, folders: [String] = ["INBOX"], read: Bool = false,
                   flagged: Bool = false, body: String? = "Body of \(String())", attachments: [RemoteAttachment] = [],
                   now: Date = TestClock.now) -> RemoteMessage {
    RemoteMessage(
        id: id, threadID: "t-\(id)", folderIDs: folders, isRead: read, isFlagged: flagged,
        date: now.addingTimeInterval(-daysAgo * 86_400),
        from: EmailAddress(name: "Sender \(id)", address: "\(id)@example.com"), to: [EmailAddress(address: "me@example.com")],
        cc: [], subject: "Subject \(id)", snippet: "Snippet \(id)", rfc822MessageID: "<\(id)@example.com>", cursor: "1",
        body: body.map { RemoteMessageBody(text: "\($0) \(id)", html: nil, attachments: attachments, issues: []) })
}

enum TestClock {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
}

struct SyncFixture {
    let database: AppDatabase
    let store: MailStore
    let states: SyncStateStore
    let provider: FakeProvider
    let engine: MailSyncEngine
    static let accountID = "gmail:me@example.com"

    init(configuration: MailSyncEngine.Configuration = .init(fullBodyCount: 2)) throws {
        database = try AppDatabase.inMemory()
        store = MailStore(database: database)
        states = SyncStateStore(database: database)
        provider = FakeProvider()
        try store.save(AccountRecord(id: Self.accountID, provider: .gmail, emailAddress: "me@example.com",
                                     displayName: nil, createdAt: TestClock.now))
        engine = MailSyncEngine(accountID: Self.accountID, provider: provider, mailStore: store, syncStateStore: states,
                                configuration: configuration, now: { TestClock.now })
    }

    func message(_ providerID: String) throws -> MessageRecord? {
        try store.message(id: MessageRecord.id(accountID: Self.accountID, providerMessageID: providerID))
    }

    func folders(of providerID: String) throws -> Set<String> {
        Set(try store.folderIDs(messageID: MessageRecord.id(accountID: Self.accountID, providerMessageID: providerID))
            .map { $0.components(separatedBy: ":").last!.removingPercentEncoding! })
    }

    func cursor() throws -> String? {
        try states.state(accountID: Self.accountID, scope: "mailbox")?.cursor
    }

    func count() throws -> Int {
        try LocalDataManager(database: database).statistics().messageCount
    }
}

@Suite("Sync engine")
struct SyncEngineTests {
    @Test func initialSyncFetchesRecentWindowWithBodiesForNewest() async throws {
        let fixture = try SyncFixture()
        for (id, days) in [("m1", 1.0), ("m2", 2), ("m3", 3), ("m4", 10), ("old", 45)] {
            await fixture.provider.add(remoteMessage(id, daysAgo: days))
        }
        let report = try await fixture.engine.sync()

        #expect(report.kind == .initial)
        #expect(report.fetched == 4)  // "old" is outside the 30-day window.
        #expect(try fixture.message("old") == nil)
        #expect(await Set(fixture.provider.fullFetches()) == ["m1", "m2"])  // fullBodyCount = 2, newest first.
        #expect(await Set(fixture.provider.metadataFetches()) == ["m3", "m4"])
        #expect(try fixture.message("m1")?.bodyState == .full)
        #expect(try fixture.message("m1")?.bodyText == "Body of  m1")
        #expect(try fixture.message("m3")?.bodyState == .metadataOnly)
        #expect(try fixture.cursor() == "100")
        #expect(try fixture.store.folders(accountID: SyncFixture.accountID).map(\.providerFolderID).sorted()
                == ["CATEGORY_PROMOTIONS", "IMPORTANT", "INBOX"])
    }

    @Test func resyncingDoesNotDuplicateOrEraseBodies() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("m1", daysAgo: 1))
        _ = try await fixture.engine.sync()
        #expect(try fixture.message("m1")?.bodyState == .full)

        // Force a second window pass: the stored message is refreshed as metadata only, keeping its body.
        try fixture.states.save(SyncStateRecord(accountId: SyncFixture.accountID, scope: "mailbox", cursor: nil))
        await fixture.provider.resetLog()
        _ = try await fixture.engine.sync()

        #expect(try fixture.count() == 1)
        #expect(await fixture.provider.metadataFetches() == ["m1"])
        #expect(try fixture.message("m1")?.bodyState == .full)
        #expect(try fixture.message("m1")?.bodyText == "Body of  m1")
    }

    @Test func incrementalSyncAppliesAdditionsDeletionsAndLabelChanges() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("keep", daysAgo: 2))
        await fixture.provider.add(remoteMessage("gone", daysAgo: 3))
        await fixture.provider.add(remoteMessage("star", daysAgo: 4))
        _ = try await fixture.engine.sync()
        #expect(try fixture.count() == 3)

        await fixture.provider.add(remoteMessage("new", daysAgo: 0))
        await fixture.provider.remove("gone")
        await fixture.provider.setCursor("200")
        await fixture.provider.setChanges([
            .added(messageID: "new"),
            .deleted(messageID: "gone"),
            .stateChanged(messageID: "keep", addedFolderIDs: [], removedFolderIDs: ["INBOX"], isRead: true, isFlagged: nil),
            .stateChanged(messageID: "star", addedFolderIDs: ["IMPORTANT"], removedFolderIDs: [], isRead: nil, isFlagged: true),
        ])
        await fixture.provider.resetLog()
        let report = try await fixture.engine.sync()

        #expect(report == SyncReport(kind: .incremental, fetched: 1, updated: 2, deleted: 1))
        #expect(try fixture.message("gone") == nil)
        #expect(try fixture.message("new")?.bodyState == .full)
        #expect(try fixture.message("keep")?.isRead == true)
        #expect(try fixture.folders(of: "keep").isEmpty)  // Archived: no longer in the inbox.
        #expect(try fixture.message("star")?.isFlagged == true)
        #expect(try fixture.folders(of: "star") == ["INBOX", "IMPORTANT"])
        #expect(await fixture.provider.fullFetches() == ["new"])  // Label changes didn't refetch.
        #expect(try fixture.cursor() == "200")
    }

    @Test func addedThenDeletedInSameWindowIsNotFetched() async throws {
        let fixture = try SyncFixture()
        _ = try await fixture.engine.sync()
        await fixture.provider.setChanges([
            .added(messageID: "flash"),
            .stateChanged(messageID: "flash", addedFolderIDs: ["IMPORTANT"], removedFolderIDs: [], isRead: nil, isFlagged: nil),
            .deleted(messageID: "flash"),
        ])
        await fixture.provider.resetLog()
        let report = try await fixture.engine.sync()
        #expect(report.fetched == 0)
        #expect(await fixture.provider.fullFetches().isEmpty)
    }

    @Test func labelChangeOnUnknownMessageFetchesIt() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("ancient", daysAgo: 90, folders: []))
        _ = try await fixture.engine.sync()
        #expect(try fixture.message("ancient") == nil)

        var moved = await fixture.provider.messages["ancient"]!
        moved.folderIDs = ["INBOX"]
        await fixture.provider.add(moved)
        await fixture.provider.setChanges([
            .stateChanged(messageID: "ancient", addedFolderIDs: ["INBOX"], removedFolderIDs: [], isRead: nil, isFlagged: nil),
        ])
        _ = try await fixture.engine.sync()
        #expect(try fixture.folders(of: "ancient") == ["INBOX"])
    }

    @Test func expiredHistoryRunsBoundedResync() async throws {
        let fixture = try SyncFixture()
        for id in ["a", "b", "c"] { await fixture.provider.add(remoteMessage(id, daysAgo: 2)) }
        _ = try await fixture.engine.sync()
        #expect(try fixture.count() == 3)

        // While offline for weeks: "b" was deleted, "d" arrived, and history expired.
        await fixture.provider.remove("b")
        await fixture.provider.add(remoteMessage("d", daysAgo: 1))
        await fixture.provider.setCursor("900")
        await fixture.provider.expireCursor()
        let report = try await fixture.engine.sync()

        #expect(report.kind == .resync)
        #expect(report.deleted == 1)
        #expect(try fixture.message("b") == nil)
        #expect(try fixture.message("d") != nil)
        #expect(try fixture.count() == 3)
        #expect(try fixture.cursor() == "900")
    }

    @Test func resyncKeepsLocalMailOlderThanTheWindow() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("recent", daysAgo: 1))
        await fixture.provider.add(remoteMessage("older", daysAgo: 60))
        _ = try await fixture.engine.sync()
        _ = try await fixture.engine.fetchOlder(inFolders: ["INBOX"], before: TestClock.now.addingTimeInterval(-29 * 86_400))
        #expect(try fixture.message("older") != nil)

        await fixture.provider.expireCursor()
        _ = try await fixture.engine.sync()
        #expect(try fixture.message("older") != nil)
    }

    @Test func messageDeletedBetweenListAndFetchIsRemovedNotFatal() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("a", daysAgo: 1))
        await fixture.provider.add(remoteMessage("vanishing", daysAgo: 2))
        await fixture.provider.vanish("vanishing")
        let report = try await fixture.engine.sync()
        #expect(report.fetched == 1)
        #expect(try fixture.message("vanishing") == nil)
        #expect(try fixture.cursor() == "100")
    }

    @Test func failureKeepsCursorAndRecordsError() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("a", daysAgo: 1))
        await fixture.provider.failNextFetch(.offline)
        await #expect(throws: MailProviderError.offline) { try await fixture.engine.sync() }
        let state = try fixture.states.state(accountID: SyncFixture.accountID, scope: "mailbox")
        #expect(state?.cursor == nil)
        #expect(state?.lastErrorDescription?.contains("offline") == true)

        // The next attempt repeats the initial sync and succeeds.
        _ = try await fixture.engine.sync()
        #expect(try fixture.message("a") != nil)
        #expect(try fixture.states.state(accountID: SyncFixture.accountID, scope: "mailbox")?.lastErrorDescription == nil)
    }

    @Test func fetchesOlderMailOnDemand() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("recent", daysAgo: 1))
        for index in 0..<3 { await fixture.provider.add(remoteMessage("old\(index)", daysAgo: 40 + Double(index))) }
        await fixture.provider.add(remoteMessage("otherFolder", daysAgo: 41, folders: ["CATEGORY_PROMOTIONS"]))
        _ = try await fixture.engine.sync()
        let oldest = try #require(try fixture.store.oldestMessageDate(inAnyOf: [FolderRecord.id(accountID: SyncFixture.accountID, providerFolderID: "INBOX")]))

        let result = try await fixture.engine.fetchOlder(inFolders: ["INBOX"], before: oldest)
        #expect(result == OlderMailResult(fetched: 3, reachedEnd: true))
        #expect(try fixture.message("otherFolder") == nil)
        #expect(try fixture.message("old0")?.bodyState == .metadataOnly)

        try await fixture.engine.fetchFullMessage(providerMessageID: "old0")
        #expect(try fixture.message("old0")?.bodyState == .full)
    }

    @Test func storesParseIssuesAndAttachmentsAndUnknownLabels() async throws {
        let fixture = try SyncFixture()
        var message = remoteMessage("a", daysAgo: 1, folders: ["INBOX", "Label_99"],
                                    attachments: [RemoteAttachment(id: "att1", filename: "a.pdf", mimeType: "application/pdf", byteCount: 10)])
        message.body?.issues = ["Unknown character set “x”."]
        await fixture.provider.add(message)
        _ = try await fixture.engine.sync()

        let stored = try #require(try fixture.message("a"))
        #expect(stored.parseIssues == "Unknown character set “x”.")
        #expect(stored.hasAttachments)
        #expect(try fixture.store.attachments(messageID: stored.id).map(\.filename) == ["a.pdf"])
        // A label not (yet) in the folder list gets a placeholder rather than breaking the foreign key.
        #expect(try fixture.folders(of: "a") == ["INBOX", "Label_99"])
    }

    @Test func unreadCountsAndMailboxQueries() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("a", daysAgo: 1, folders: ["INBOX", "CATEGORY_PROMOTIONS"]))
        await fixture.provider.add(remoteMessage("b", daysAgo: 2, folders: ["INBOX"], read: true))
        await fixture.provider.add(remoteMessage("c", daysAgo: 3, folders: ["CATEGORY_PROMOTIONS"]))
        _ = try await fixture.engine.sync()
        let id = { FolderRecord.id(accountID: SyncFixture.accountID, providerFolderID: $0) }

        #expect(try fixture.store.unreadCount(inAnyOf: [id("INBOX")]) == 1)
        #expect(try fixture.store.unreadCount(inAnyOf: [id("CATEGORY_PROMOTIONS"), id("INBOX")]) == 2)
        #expect(try fixture.store.messageSummaries(inAnyOf: [id("INBOX")]).map(\.subject) == ["Subject a", "Subject b"])
        // A message in two folders appears once.
        #expect(try fixture.store.messageSummaries(inAnyOf: [id("INBOX"), id("CATEGORY_PROMOTIONS")]).count == 3)
    }

    @Test func concurrentSyncCallsShareOnePass() async throws {
        let fixture = try SyncFixture()
        for id in ["a", "b", "c"] { await fixture.provider.add(remoteMessage(id, daysAgo: 1)) }
        async let first = fixture.engine.sync()
        async let second = fixture.engine.sync()
        _ = try await (first, second)
        #expect(await fixture.provider.fullFetches().count + fixture.provider.metadataFetches().count == 3)
    }
}

@Suite("Change plan")
struct ChangePlanTests {
    @Test func laterChangesWin() {
        let plan = ChangePlan([
            .added(messageID: "a"),
            .deleted(messageID: "a"),
            .deleted(messageID: "b"),
            .stateChanged(messageID: "b", addedFolderIDs: ["X"], removedFolderIDs: [], isRead: nil, isFlagged: nil),
            .stateChanged(messageID: "c", addedFolderIDs: [], removedFolderIDs: [], isRead: true, isFlagged: nil),
        ])
        #expect(plan.added.isEmpty)
        #expect(plan.deleted == ["a", "b"])
        #expect(plan.stateChanges.map(\.providerMessageID) == ["c"])
    }
}

@Suite("Attachments")
struct AttachmentServiceTests {
    @Test func downloadsOnceStoresEncryptedAndCleansUpTemporaryCopies() async throws {
        let fixture = try SyncFixture()
        await fixture.provider.add(remoteMessage("a", daysAgo: 1, attachments: [
            RemoteAttachment(id: "att1", filename: "../../Report.pdf", mimeType: "application/pdf", byteCount: 21),
        ]))
        let secret = Data("SECRET-ATTACHMENT-BODY".utf8)
        await fixture.provider.setAttachment(secret, id: "att1")
        _ = try await fixture.engine.sync()

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("slatemail-att-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }  // Best-effort test cleanup.
        let fileStore = EncryptedFileStore(directory: root.appendingPathComponent("store"), key: SymmetricKey(size: .bits256))
        let service = AttachmentService(provider: fixture.provider, mailStore: fixture.store, fileStore: fileStore,
                                        temporaryRoot: root.appendingPathComponent("open"), now: { TestClock.now })
        let messageID = MessageRecord.id(accountID: SyncFixture.accountID, providerMessageID: "a")
        let attachment = try #require(try fixture.store.attachments(messageID: messageID).first)
        #expect(attachment.downloadedAt == nil)  // Nothing is downloaded during sync.

        let url = try await service.openTemporaryCopy(attachmentID: attachment.id)
        #expect(try Data(contentsOf: url) == secret)
        #expect(url.lastPathComponent == "_.._Report.pdf")
        #expect(try fixture.store.attachment(id: attachment.id)?.downloadedAt == TestClock.now)

        // Sealed on disk: the plaintext doesn't appear in the store.
        let sealedURL = try fileStore.url(for: AttachmentService.storageIdentifier(for: attachment.id))
        #expect(try Data(contentsOf: sealedURL).range(of: secret) == nil)

        try service.discardTemporaryCopy(url)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))

        // Opening again decrypts the stored copy without another download.
        let again = try await service.openTemporaryCopy(attachmentID: attachment.id)
        #expect(await fixture.provider.attachmentFetches == 1)
        try AttachmentService.purgeTemporaryCopies(root: root.appendingPathComponent("open"))
        #expect(!FileManager.default.fileExists(atPath: again.path))
    }

    @Test func refusesToDeleteFilesOutsideTheTemporaryRoot() throws {
        let fixture = try SyncFixture()
        let service = AttachmentService(provider: fixture.provider, mailStore: fixture.store,
                                        fileStore: EncryptedFileStore(directory: FileManager.default.temporaryDirectory, key: SymmetricKey(size: .bits256)),
                                        temporaryRoot: FileManager.default.temporaryDirectory.appendingPathComponent("root"))
        #expect(throws: AttachmentError.notATemporaryCopy) {
            try service.discardTemporaryCopy(URL(fileURLWithPath: "/Users/someone/Documents/file.pdf"))
        }
    }

    @Test func sanitisesFilenames() {
        #expect(AttachmentService.safeFilename("a/b:c.txt") == "a_b_c.txt")
        #expect(AttachmentService.safeFilename("...hidden") == "hidden")
        #expect(AttachmentService.safeFilename("   ") == "attachment")
    }
}
