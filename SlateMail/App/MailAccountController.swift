import AppKit
import Foundation
import Network
import Observation
import OSLog
import SlateMailDomain
import SlateMailEmail
import SlateMailGmail
import SlateMailPersistence
import SlateMailSecurity

/// Owns the connected mail account: sign-in, the sync engine, background sync, connectivity and attachment access.
///
/// One account at a time (Milestone 3). Everything here only reads mail; nothing changes anything on the server.
@MainActor
@Observable
final class MailAccountController {
    enum SyncStatus: Equatable {
        case idle
        case syncing(SyncProgress?)
        case upToDate(Date)
        case offline(lastSynced: Date?)
        case failed(String, lastSynced: Date?)
        case needsReauthentication(String)
    }

    private(set) var account: ConnectedAccount?
    private(set) var syncStatus: SyncStatus = .idle
    private(set) var isConnecting = false
    private(set) var isDisconnecting = false
    /// Why the last connect attempt failed. Cleared on the next attempt.
    private(set) var connectionError: String?
    /// Something the user should know after disconnecting (e.g. revocation at Google failed).
    private(set) var disconnectNotice: String?
    private(set) var unreadCounts: [MailboxKind: Int] = [:]
    /// Bumped whenever stored mail changes, so lists reload.
    private(set) var revision = 0
    private(set) var isOnline = true
    /// When the current Google sign-in was issued (Testing-mode sign-ins expire after 7 days).
    private(set) var signedInAt: Date?
    /// When mail was last brought up to date. `nil` until the first sync completes.
    private(set) var lastSynced: Date?
    /// Why Gmail sign-in isn't available in this build (no OAuth client ID). `nil` when it is.
    let configurationError: String?

    @ObservationIgnored private let oauthConfiguration: GoogleOAuthConfiguration?
    @ObservationIgnored private let credentialStore: GoogleCredentialStore
    @ObservationIgnored private let authenticator: any WebAuthenticator
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored var onDataChanged: () -> Void = {}

    @ObservationIgnored private var mailStore: MailStore?
    @ObservationIgnored private var syncStateStore: SyncStateStore?
    @ObservationIgnored private var fileStore: EncryptedFileStore?
    @ObservationIgnored private var database: AppDatabase?
    @ObservationIgnored private var engine: MailSyncEngine?
    @ObservationIgnored private var attachmentService: AttachmentService?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "MailAccount")

    static let syncInterval: TimeInterval = 5 * 60

    init(clientID: String?, secretStore: any SecretStore, authenticator: any WebAuthenticator, session: URLSession = .shared) {
        do {
            oauthConfiguration = try GoogleOAuthConfiguration(clientID: clientID)
            configurationError = nil
        } catch {
            oauthConfiguration = nil
            configurationError = error.localizedDescription
        }
        credentialStore = GoogleCredentialStore(store: secretStore)
        self.authenticator = authenticator
        self.session = session
        startNetworkMonitor()
    }

    var mailStoreForReading: MailStore? { mailStore }
    var canSync: Bool { engine != nil && account != nil }
    var isSyncing: Bool { if case .syncing = syncStatus { true } else { false } }

    // MARK: Storage lifecycle

    /// Called whenever local storage opens (launch, or after "Erase All Local Data").
    func attach(database: AppDatabase?, fileStore: EncryptedFileStore?) {
        stopSync()
        self.database = database
        self.fileStore = fileStore
        mailStore = database.map(MailStore.init)
        syncStateStore = database.map(SyncStateStore.init)
        account = nil
        engine = nil
        attachmentService = nil
        signedInAt = nil
        unreadCounts = [:]
        syncStatus = .idle
        revision += 1
        guard let mailStore else { return }

        do {
            guard let record = try mailStore.accounts().first(where: { $0.provider == .gmail }) else { return }
            account = ConnectedAccount(id: record.id, provider: .gmail, emailAddress: record.emailAddress)
            lastSynced = try lastSyncDate(accountID: record.id)
            refreshUnreadCounts()
            guard let credential = try credentialStore.credential(accountID: record.id) else {
                syncStatus = .needsReauthentication("SlateMail's Google sign-in is missing from your Keychain. Reconnect to keep your mail up to date.")
                return
            }
            guard configureEngine(accountID: record.id, credential: credential, initialAccessToken: nil) else { return }
            startBackgroundSync()
            syncNow()
        } catch {
            syncStatus = .failed("SlateMail couldn't load the connected account. \(error.localizedDescription)", lastSynced: nil)
        }
    }

    // MARK: Connect / disconnect

    @ObservationIgnored private var connectTask: Task<Void, Never>?

    /// Starts sign-in in the default browser. `cancelConnect()` stops waiting for it.
    func beginConnect() {
        connectTask?.cancel()
        connectTask = Task { await connect() }
    }

    /// Stops waiting for the browser (the user closed the tab or changed their mind).
    func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
    }

    func connect() async {
        guard let oauthConfiguration else {
            connectionError = configurationError
            return
        }
        guard let mailStore else {
            connectionError = "Local storage is unavailable, so SlateMail can't store mail. See Settings → Privacy."
            return
        }
        isConnecting = true
        connectionError = nil
        defer { isConnecting = false }

        let oauth = GoogleOAuthClient(configuration: oauthConfiguration, session: session)
        let connector = GmailAccountConnector(oauth: oauth, authenticator: authenticator, credentials: credentialStore, session: session)
        do {
            let connected = try await connector.connect(loginHint: account?.emailAddress)
            if let existing = account, existing.id != connected.accountID {
                // One account at a time: don't silently replace the connected one.
                try? credentialStore.delete(accountID: connected.accountID)  // Nothing else references it yet.
                try? await oauth.revoke(token: connected.credential.refreshToken)  // Best effort: the grant is unused.
                connectionError = "You signed in as \(connected.emailAddress), but SlateMail is connected to \(existing.emailAddress). Disconnect first to switch accounts."
                return
            }
            if try !mailStore.accounts().contains(where: { $0.id == connected.accountID }) {
                try mailStore.save(AccountRecord(id: connected.accountID, provider: .gmail, emailAddress: connected.emailAddress,
                                                 displayName: nil, createdAt: .now))
            }
            account = ConnectedAccount(id: connected.accountID, provider: .gmail, emailAddress: connected.emailAddress)
            disconnectNotice = nil
            stopSync()
            guard configureEngine(accountID: connected.accountID, credential: connected.credential,
                                  initialAccessToken: connected.initialAccessToken) else { return }
            syncStatus = .idle
            startBackgroundSync()
            syncNow()
            onDataChanged()
        } catch GoogleAuthError.cancelled {
            // The user closed the sign-in sheet; nothing to report.
        } catch {
            connectionError = error.localizedDescription
            logger.error("Gmail connection failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Signs out, revokes SlateMail's access at Google and deletes everything cached for the account on this Mac.
    func disconnect() async {
        guard let account else { return }
        isDisconnecting = true
        defer { isDisconnecting = false }
        stopSync()
        var problems: [String] = []

        do {
            if let credential = try credentialStore.credential(accountID: account.id), let oauthConfiguration {
                do {
                    try await GoogleOAuthClient(configuration: oauthConfiguration, session: session).revoke(token: credential.refreshToken)
                } catch {
                    problems.append("SlateMail couldn't revoke its access at Google (\(error.localizedDescription)). You can remove it at myaccount.google.com/permissions.")
                }
            }
            try credentialStore.delete(accountID: account.id)
        } catch {
            problems.append("The sign-in couldn't be removed from your Keychain: \(error.localizedDescription)")
        }

        do {
            try mailStore?.deleteAccount(id: account.id)
            if let database { try AIDataStore(database: database).deleteAll() }
            try fileStore?.deleteAll()
        } catch {
            problems.append("Some local data couldn't be deleted: \(error.localizedDescription). Use Settings → Privacy → Erase All Local Data.")
        }
        do {
            try AttachmentService.purgeTemporaryCopies()
        } catch {
            problems.append("Temporary attachment copies couldn't be deleted: \(error.localizedDescription)")
        }

        self.account = nil
        engine = nil
        attachmentService = nil
        signedInAt = nil
        lastSynced = nil
        unreadCounts = [:]
        syncStatus = .idle
        connectionError = nil
        disconnectNotice = problems.isEmpty ? nil : problems.joined(separator: "\n")
        revision += 1
        onDataChanged()
    }

    // MARK: Sync

    /// Get Mail (⇧⌘N), launch, reconnection and the background scheduler all come through here.
    func syncNow() {
        guard syncTask == nil, let engine else { return }
        if case .needsReauthentication = syncStatus { return }
        syncStatus = .syncing(nil)
        syncTask = Task { [weak self] in
            await self?.runSync(engine)
            self?.syncTask = nil
        }
    }

    private func syncAndWait() async {
        syncNow()
        await syncTask?.value
    }

    private func runSync(_ engine: MailSyncEngine) async {
        do {
            _ = try await engine.sync { [weak self] progress in
                Task { @MainActor in self?.updateProgress(progress) }
            }
            lastSynced = .now
            syncStatus = .upToDate(.now)
        } catch let error as MailProviderError {
            switch error {
            case .reauthenticationRequired(let reason):
                syncStatus = .needsReauthentication(reason)
            case .offline:
                syncStatus = .offline(lastSynced: lastSynced)
            case .cancelled:
                syncStatus = lastSynced.map { .upToDate($0) } ?? .idle
            default:
                syncStatus = .failed(error.localizedDescription, lastSynced: lastSynced)
            }
        } catch {
            syncStatus = .failed("Sync couldn't save mail on this Mac. \(error.localizedDescription)", lastSynced: lastSynced)
        }
        refreshUnreadCounts()
        revision += 1
        onDataChanged()
    }

    private func updateProgress(_ progress: SyncProgress) {
        guard case .syncing = syncStatus else { return }
        syncStatus = .syncing(progress.total > 1 ? progress : nil)
    }

    private func stopSync() {
        syncTask?.cancel()
        syncTask = nil
        scheduler?.invalidate()
        scheduler = nil
    }

    /// Background sync while the app runs. `NSBackgroundActivityScheduler` defers work under low power or heavy load;
    /// nothing relies on macOS waking a terminated app.
    private func startBackgroundSync() {
        scheduler?.invalidate()
        let scheduler = NSBackgroundActivityScheduler(identifier: "xyz.elipseday.slatemail.mail-sync")
        scheduler.repeats = true
        scheduler.interval = Self.syncInterval
        scheduler.tolerance = 60
        scheduler.qualityOfService = .utility
        scheduler.schedule { [weak self] completion in
            Task { @MainActor in
                await self?.syncAndWait()
                completion(.finished)
            }
        }
        self.scheduler = scheduler
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(online: online) }
        }
        monitor.start(queue: DispatchQueue(label: "xyz.elipseday.slatemail.network"))
        pathMonitor = monitor
    }

    private func networkChanged(online: Bool) {
        let wasOnline = isOnline
        isOnline = online
        if online, !wasOnline {
            syncNow()
        } else if !online, case .upToDate = syncStatus {
            syncStatus = .offline(lastSynced: lastSynced)
        }
    }

    // MARK: Mailboxes

    /// Gmail labels behind each mailbox. Important = Gmail's IMPORTANT label and Newsletters = Promotions + Updates
    /// until AI classification arrives in Milestone 5.
    static func providerFolderIDs(for kind: MailboxKind) -> [String] {
        switch kind {
        case .inbox: ["INBOX"]
        case .important: ["IMPORTANT"]
        case .newsletters: ["CATEGORY_PROMOTIONS", "CATEGORY_UPDATES"]
        }
    }

    func localFolderIDs(for kind: MailboxKind) -> [String] {
        guard let account else { return [] }
        return Self.providerFolderIDs(for: kind).map { FolderRecord.id(accountID: account.id, providerFolderID: $0) }
    }

    func refreshUnreadCounts() {
        guard let mailStore, account != nil else {
            unreadCounts = [:]
            return
        }
        var counts: [MailboxKind: Int] = [:]
        for kind in [MailboxKind.inbox, .important, .newsletters] {
            do {
                counts[kind] = try mailStore.unreadCount(inAnyOf: localFolderIDs(for: kind))
            } catch {
                logger.error("Unread count failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        unreadCounts = counts
    }

    /// Fetches one page of mail older than anything stored in the mailbox.
    func fetchOlder(in kind: MailboxKind) async throws -> OlderMailResult {
        guard let engine, let mailStore else { throw MailProviderError.reauthenticationRequired("Connect an account first.") }
        let before = try mailStore.oldestMessageDate(inAnyOf: localFolderIDs(for: kind)) ?? .now
        let result = try await engine.fetchOlder(inFolders: Self.providerFolderIDs(for: kind), before: before)
        refreshUnreadCounts()
        revision += 1
        onDataChanged()
        return result
    }

    /// Downloads the body of a message stored as metadata only.
    func loadFullMessage(providerMessageID: String) async throws {
        guard let engine else {
            throw MailProviderError.reauthenticationRequired("Reconnect your account to download this message.")
        }
        try await engine.fetchFullMessage(providerMessageID: providerMessageID)
        revision += 1
    }

    // MARK: Attachments

    func openAttachment(id: String) async throws -> URL {
        guard let attachmentService else {
            throw MailProviderError.reauthenticationRequired("Reconnect your account to download attachments.")
        }
        let url = try await attachmentService.openTemporaryCopy(attachmentID: id)
        onDataChanged()
        return url
    }

    func discardAttachmentCopy(_ url: URL) throws {
        try attachmentService?.discardTemporaryCopy(url)
    }

    // MARK: Helpers

    @discardableResult
    private func configureEngine(accountID: String, credential: GoogleCredential,
                                 initialAccessToken: (token: String, expiresAt: Date)?) -> Bool {
        guard let oauthConfiguration, let mailStore, let syncStateStore else {
            syncStatus = .failed(configurationError ?? "Local storage is unavailable.", lastSynced: lastSynced)
            return false
        }
        let credentialStore = self.credentialStore
        let logger = self.logger
        let tokens = GoogleTokenProvider(
            credential: credential,
            oauth: GoogleOAuthClient(configuration: oauthConfiguration, session: session),
            initialAccessToken: initialAccessToken,
            onCredentialChange: { updated in
                do {
                    try credentialStore.save(updated, accountID: accountID)
                } catch {
                    logger.error("Couldn't store the rotated Google sign-in: \(error.localizedDescription, privacy: .public)")
                }
            })
        let provider = GmailProvider(tokens: tokens, session: session)
        engine = MailSyncEngine(accountID: accountID, provider: provider, mailStore: mailStore, syncStateStore: syncStateStore)
        if let fileStore {
            attachmentService = AttachmentService(provider: provider, mailStore: mailStore, fileStore: fileStore)
        }
        signedInAt = credential.issuedAt
        return true
    }

    private func lastSyncDate(accountID: String) throws -> Date? {
        guard let state = try syncStateStore?.state(accountID: accountID, scope: "mailbox") else { return nil }
        return [state.lastFullSyncAt, state.lastIncrementalSyncAt].compactMap { $0 }.max()
    }
}
