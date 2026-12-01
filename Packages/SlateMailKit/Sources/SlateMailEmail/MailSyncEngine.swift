import Foundation
import OSLog
import SlateMailDomain
import SlateMailPersistence

/// What a sync pass did. Counts only; never message content.
public struct SyncReport: Sendable, Equatable {
    public enum Kind: String, Sendable { case initial, incremental, resync }

    public var kind: Kind
    public var fetched: Int
    public var updated: Int
    public var deleted: Int

    public init(kind: Kind, fetched: Int = 0, updated: Int = 0, deleted: Int = 0) {
        self.kind = kind
        self.fetched = fetched
        self.updated = updated
        self.deleted = deleted
    }
}

/// Progress for the UI during long passes.
public struct SyncProgress: Sendable, Equatable {
    public var completed: Int
    public var total: Int

    public init(completed: Int, total: Int) {
        self.completed = completed
        self.total = total
    }
}

public struct OlderMailResult: Sendable, Equatable {
    public var fetched: Int
    /// `true` when the provider has nothing older in these folders.
    public var reachedEnd: Bool

    public init(fetched: Int, reachedEnd: Bool) {
        self.fetched = fetched
        self.reachedEnd = reachedEnd
    }
}

/// Keeps the local store in step with a `MailProvider` (ARCHITECTURE.md §8).
///
/// - Initial sync: the last `initialWindow` of mail. The newest `fullBodyCount` messages are fetched with bodies,
///   the rest as metadata (bodies load on demand when opened).
/// - Incremental sync: provider changes since the stored cursor — additions, deletions, label and read/flag changes.
/// - Expired cursor: a bounded resync of the same window, which also removes local messages the server no longer has.
///
/// The cursor is read *before* listing, so changes that happen during a long initial sync are picked up by the next
/// incremental pass. It is stored only after a pass completes, so an interrupted pass is simply repeated; upserts
/// keyed on deterministic IDs make repeats harmless.
public actor MailSyncEngine {
    public struct Configuration: Sendable {
        public var initialWindow: TimeInterval
        public var fullBodyCount: Int
        public var maxInitialMessages: Int
        public var maxConcurrentFetches: Int
        public var olderPageSize: Int
        public var scope: String

        public init(initialWindow: TimeInterval = 30 * 86_400, fullBodyCount: Int = 150, maxInitialMessages: Int = 2_000,
                    maxConcurrentFetches: Int = 4, olderPageSize: Int = 50, scope: String = "mailbox") {
            self.initialWindow = initialWindow
            self.fullBodyCount = fullBodyCount
            self.maxInitialMessages = maxInitialMessages
            self.maxConcurrentFetches = max(1, maxConcurrentFetches)
            self.olderPageSize = olderPageSize
            self.scope = scope
        }
    }

    public nonisolated let accountID: String
    private let provider: any MailProvider
    private let mailStore: MailStore
    private let syncStateStore: SyncStateStore
    private let configuration: Configuration
    private let now: @Sendable () -> Date
    private var inFlight: Task<SyncReport, any Error>?
    private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "Sync")

    public init(accountID: String, provider: any MailProvider, mailStore: MailStore, syncStateStore: SyncStateStore,
                configuration: Configuration = Configuration(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.accountID = accountID
        self.provider = provider
        self.mailStore = mailStore
        self.syncStateStore = syncStateStore
        self.configuration = configuration
        self.now = now
    }

    // MARK: Sync

    /// Runs one sync pass. Concurrent callers share the pass already in progress.
    public func sync(progress: (@Sendable (SyncProgress) -> Void)? = nil) async throws -> SyncReport {
        if let inFlight { return try await inFlight.value }
        let task = Task { try await self.performSync(progress: progress) }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    private func performSync(progress: (@Sendable (SyncProgress) -> Void)?) async throws -> SyncReport {
        do {
            let state = try syncStateStore.state(accountID: accountID, scope: configuration.scope)
            let report: SyncReport
            if let cursor = state?.cursor {
                do {
                    report = try await incrementalSync(from: cursor)
                } catch MailProviderError.cursorExpired {
                    logger.notice("Change history expired; running a bounded resync.")
                    report = try await windowSync(kind: .resync, progress: progress)
                }
            } else {
                report = try await windowSync(kind: .initial, progress: progress)
            }
            logger.info("Sync \(report.kind.rawValue, privacy: .public) finished: \(report.fetched) fetched, \(report.updated) updated, \(report.deleted) deleted.")
            return report
        } catch {
            recordError(error)
            throw error
        }
    }

    /// Initial sync, or bounded resync after the cursor expired.
    private func windowSync(kind: SyncReport.Kind, progress: (@Sendable (SyncProgress) -> Void)?) async throws -> SyncReport {
        let profile = try await provider.profile()
        try await syncFolders()

        let windowStart = now().addingTimeInterval(-configuration.initialWindow)
        var ids: [String] = []
        var pageToken: String?
        var listIsComplete = true
        repeat {
            let page = try await provider.listMessageIDs(
                MessageListQuery(receivedAfter: windowStart, pageSize: min(500, configuration.maxInitialMessages)),
                pageToken: pageToken)
            ids.append(contentsOf: page.ids)
            pageToken = page.nextPageToken
            if ids.count >= configuration.maxInitialMessages {
                listIsComplete = pageToken == nil && ids.count == configuration.maxInitialMessages
                ids = Array(ids.prefix(configuration.maxInitialMessages))
                break
            }
        } while pageToken != nil

        // Newest first: the first `fullBodyCount` get bodies unless already stored.
        let stored = try mailStore.storedProviderMessageIDs(accountID: accountID, among: ids)
        let requests = ids.enumerated().map { index, id in
            (id, (index < configuration.fullBodyCount && !stored.contains(id)) ? MessageDetailLevel.full : .metadata)
        }
        let fetched = try await fetchAndStore(requests, progress: progress)

        var deleted = 0
        if kind == .resync, listIsComplete {
            // Anything stored in the window that the server no longer lists has been deleted (or moved to spam/trash,
            // which sync excludes). Older mail can't be checked cheaply and is left alone.
            let serverIDs = Set(ids)
            let gone = try mailStore.providerMessageIDs(accountID: accountID, since: windowStart).subtracting(serverIDs)
            if !gone.isEmpty {
                try mailStore.deleteMessages(accountID: accountID, providerMessageIDs: Array(gone))
                deleted = gone.count
            }
        }

        try saveState { state in
            state.cursor = profile.cursor
            state.lastFullSyncAt = self.now()
            state.lastErrorDescription = nil
        }
        return SyncReport(kind: kind, fetched: fetched, deleted: deleted)
    }

    private func incrementalSync(from cursor: String) async throws -> SyncReport {
        var changes: [MailChange] = []
        var pageToken: String?
        var newCursor = cursor
        repeat {
            let page = try await provider.changes(since: cursor, pageToken: pageToken)
            changes.append(contentsOf: page.changes)
            pageToken = page.nextPageToken
            newCursor = page.cursor
        } while pageToken != nil

        if !changes.isEmpty { try await syncFolders() }
        let plan = ChangePlan(changes)

        if !plan.deleted.isEmpty {
            try mailStore.deleteMessages(accountID: accountID, providerMessageIDs: Array(plan.deleted))
        }
        var toFetch = plan.added
        var updated = 0
        for var change in plan.stateChanges where !toFetch.contains(change.providerMessageID) {
            change.addedFolderIDs = change.addedFolderIDs.map { FolderRecord.id(accountID: accountID, providerFolderID: $0) }
            change.removedFolderIDs = change.removedFolderIDs.map { FolderRecord.id(accountID: accountID, providerFolderID: $0) }
            if try mailStore.apply(change, accountID: accountID) {
                updated += 1
            } else {
                // A label change on mail we don't have (e.g. an old message moved back to the inbox): fetch it.
                toFetch.insert(change.providerMessageID)
            }
        }
        let fetched = try await fetchAndStore(toFetch.sorted().map { ($0, .full) }, progress: nil)

        try saveState { state in
            state.cursor = newCursor
            state.lastIncrementalSyncAt = self.now()
            state.lastErrorDescription = nil
        }
        return SyncReport(kind: .incremental, fetched: fetched, updated: updated, deleted: plan.deleted.count)
    }

    // MARK: On demand

    /// Downloads the full body of a message that was stored as metadata only.
    public func fetchFullMessage(providerMessageID: String) async throws {
        _ = try await fetchAndStore([(providerMessageID, .full)], progress: nil)
    }

    /// Fetches one page of mail older than `before` in any of the given provider folders.
    public func fetchOlder(inFolders providerFolderIDs: [String], before: Date) async throws -> OlderMailResult {
        let page = try await provider.listMessageIDs(
            MessageListQuery(receivedBefore: before, folderIDs: providerFolderIDs, pageSize: configuration.olderPageSize),
            pageToken: nil)
        let stored = try mailStore.storedProviderMessageIDs(accountID: accountID, among: page.ids)
        let missing = page.ids.filter { !stored.contains($0) }
        let fetched = try await fetchAndStore(missing.map { ($0, .metadata) }, progress: nil)
        return OlderMailResult(fetched: fetched, reachedEnd: page.nextPageToken == nil)
    }

    // MARK: Internals

    private func syncFolders() async throws {
        let folders = try await provider.listFolders().map { folder in
            FolderRecord(accountId: accountID, providerFolderID: folder.id, name: folder.name, kind: folder.role.recordKind)
        }
        try mailStore.replaceFolders(folders, accountID: accountID)
    }

    /// Fetches messages with bounded concurrency and stores them in batches. Messages deleted on the server between
    /// listing and fetching (404) are removed locally rather than failing the pass.
    private func fetchAndStore(_ requests: [(String, MessageDetailLevel)],
                               progress: (@Sendable (SyncProgress) -> Void)?) async throws -> Int {
        guard !requests.isEmpty else { return 0 }
        let provider = self.provider
        var stored = 0
        var vanished: [String] = []
        var batch: [RemoteMessage] = []
        var completed = 0
        progress?(SyncProgress(completed: 0, total: requests.count))

        try await withThrowingTaskGroup(of: (String, RemoteMessage?).self) { group in
            var iterator = requests.makeIterator()
            func addNext() {
                guard let (id, detail) = iterator.next() else { return }
                group.addTask {
                    do {
                        return (id, try await provider.fetchMessage(id: id, detail: detail))
                    } catch MailProviderError.notFound {
                        return (id, nil)
                    }
                }
            }
            for _ in 0..<configuration.maxConcurrentFetches { addNext() }
            while let (id, message) = try await group.next() {
                if let message { batch.append(message) } else { vanished.append(id) }
                completed += 1
                if batch.count >= 50 {
                    try store(batch)
                    stored += batch.count
                    batch.removeAll()
                    progress?(SyncProgress(completed: completed, total: requests.count))
                }
                addNext()
            }
        }
        if !batch.isEmpty {
            try store(batch)
            stored += batch.count
        }
        if !vanished.isEmpty {
            try mailStore.deleteMessages(accountID: accountID, providerMessageIDs: vanished)
        }
        progress?(SyncProgress(completed: requests.count, total: requests.count))
        return stored
    }

    private func store(_ messages: [RemoteMessage]) throws {
        var synced: [SyncedMessage] = []
        var threads: [String: ThreadRecord] = [:]
        for message in messages {
            let thread = ThreadRecord(accountId: accountID, providerThreadID: message.threadID,
                                      subject: message.subject, lastMessageAt: message.date)
            if let existing = threads[thread.id], existing.lastMessageAt >= thread.lastMessageAt {
                // Keep the newest message's subject and date for the thread.
            } else {
                threads[thread.id] = thread
            }
            synced.append(Self.syncedMessage(message, accountID: accountID, threadID: thread.id))
        }
        try mailStore.upsertSynced(synced, threads: Array(threads.values))
    }

    static func syncedMessage(_ message: RemoteMessage, accountID: String, threadID: String) -> SyncedMessage {
        let issues = message.issues + (message.body?.issues ?? [])
        let record = MessageRecord(
            accountId: accountID, threadId: threadID, providerMessageID: message.id,
            rfc822MessageID: message.rfc822MessageID, from: message.from, to: message.to, cc: message.cc,
            date: message.date, subject: message.subject, snippet: message.snippet,
            bodyText: message.body?.text, bodyHTML: message.body?.html,
            isRead: message.isRead, isFlagged: message.isFlagged,
            hasAttachments: !(message.body?.attachments.isEmpty ?? true),
            providerHistoryID: message.cursor,
            bodyState: message.body == nil ? .metadataOnly : .full,
            parseIssues: issues.isEmpty ? nil : issues.joined(separator: "\n"))
        let attachments = message.body.map { body in
            body.attachments.map {
                AttachmentRecord(messageId: record.id, providerAttachmentID: $0.id, filename: $0.filename,
                                 mimeType: $0.mimeType, byteCount: $0.byteCount)
            }
        }
        let folderIDs = message.folderIDs.map { FolderRecord.id(accountID: accountID, providerFolderID: $0) }
        return SyncedMessage(record: record, folderIDs: folderIDs, attachments: attachments)
    }

    private func saveState(_ update: (inout SyncStateRecord) -> Void) throws {
        var state = try syncStateStore.state(accountID: accountID, scope: configuration.scope)
            ?? SyncStateRecord(accountId: accountID, scope: configuration.scope)
        update(&state)
        try syncStateStore.save(state)
    }

    private func recordError(_ error: any Error) {
        // Error descriptions are SlateMail's own strings (no email content).
        let description = (error as? LocalizedError)?.errorDescription ?? String(describing: type(of: error))
        do {
            try saveState { $0.lastErrorDescription = description }
        } catch {
            logger.error("Couldn't record the sync error: \(error.localizedDescription, privacy: .public)")
        }
        logger.error("Sync failed: \(description, privacy: .public)")
    }
}

/// Reduces an ordered list of provider changes to what must happen locally. Later changes win:
/// a message added then deleted in the same window is only deleted; state changes to deleted messages are dropped.
struct ChangePlan {
    var added: Set<String> = []
    var deleted: Set<String> = []
    var stateChanges: [MessageStateChange] = []

    init(_ changes: [MailChange]) {
        for change in changes {
            switch change {
            case .added(let id):
                added.insert(id)
                deleted.remove(id)
            case .deleted(let id):
                deleted.insert(id)
                added.remove(id)
            case .stateChanged(let id, let addedFolders, let removedFolders, let isRead, let isFlagged):
                stateChanges.append(MessageStateChange(providerMessageID: id, addedFolderIDs: addedFolders,
                                                       removedFolderIDs: removedFolders, isRead: isRead, isFlagged: isFlagged))
            }
        }
        let deleted = self.deleted
        stateChanges.removeAll { deleted.contains($0.providerMessageID) }
    }
}

extension FolderRole {
    var recordKind: FolderRecord.Kind {
        switch self {
        case .inbox: .inbox
        case .sent: .sent
        case .drafts: .drafts
        case .trash: .trash
        case .spam: .spam
        case .archive: .archive
        case .label: .label
        }
    }
}
