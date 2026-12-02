import AppKit
import Observation
import SwiftUI
import OSLog
import SlateMailDomain
import SlateMailEmail
import SlateMailPersistence
import SlateMailSecurity
import SlateMailSettings

/// Composition root. Owns long-lived services and the app-wide state features read from.
///
/// It owns the encrypted database, the mail account controller (Milestone 3) and the AI controller (Milestone 4).
/// Features receive them through the SwiftUI environment or initialisers, never through globals.
@MainActor
@Observable
final class AppEnvironment {
    let preferencesStore: PreferencesStore
    let launchAtLogin: LaunchAtLoginModel
    let navigation: NavigationModel
    /// The connected mail account, its sync engine and attachments.
    let mail: MailAccountController

    /// AI provider configuration, consent and the router.
    let ai: AIController

    /// The connected email account, if any.
    var account: ConnectedAccount? { mail.account }
    /// The user's selected AI provider and model, or `nil` when AI is off.
    var aiProvider: SelectedAIProvider? { ai.selectedProvider }

    /// Encrypted local storage. `nil` when it couldn't be opened; see `storageError`.
    private(set) var database: AppDatabase?
    /// Why local storage is unavailable, if it is. Shown at launch and in Settings → Privacy.
    private(set) var storageError: AppDatabaseError?
    private(set) var storageStatistics: StorageStatistics = .empty
    /// The most recent failure of a data-control action (delete AI data, erase), shown in Settings → Privacy.
    private(set) var dataControlError: String?

    @ObservationIgnored let storageLocation: AppDatabase.Location?
    @ObservationIgnored let keyProvider: DatabaseKeyProvider
    @ObservationIgnored private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "AppEnvironment")

    /// DEBUG-only fixture content for reviewing layouts. `nil` in normal use and in every release build.
    let previewContent: PreviewContent?

    init(
        preferencesStore: PreferencesStore,
        launchAtLogin: LaunchAtLoginModel,
        navigation: NavigationModel = NavigationModel(),
        mail: MailAccountController,
        ai: AIController,
        storageLocation: AppDatabase.Location?,
        keyProvider: DatabaseKeyProvider,
        previewContent: PreviewContent? = nil
    ) {
        self.preferencesStore = preferencesStore
        self.launchAtLogin = launchAtLogin
        self.navigation = navigation
        self.mail = mail
        self.ai = ai
        self.storageLocation = storageLocation
        self.keyProvider = keyProvider
        self.previewContent = previewContent
        mail.onDataChanged = { [weak self] in self?.refreshStorageStatistics() }
        // Decrypted attachment copies from a previous run (e.g. after a crash) never outlive it.
        do {
            try AttachmentService.purgeTemporaryCopies()
        } catch {
            logger.error("Couldn't delete old temporary attachment copies: \(error.localizedDescription, privacy: .public)")
        }
        openStorage()
    }

    static func live() -> AppEnvironment {
        let location: AppDatabase.Location?
        var locationError: AppDatabaseError?
        do {
            location = try AppDatabase.Location.applicationSupport()
        } catch {
            location = nil
            locationError = .fileSystem(error.localizedDescription)
        }
        let secrets = KeychainSecretStore()
        let preferences = PreferencesStore()
        let environment = AppEnvironment(
            preferencesStore: preferences,
            launchAtLogin: LaunchAtLoginModel(controller: SystemLaunchAtLogin()),
            mail: MailAccountController(
                // Filled at build time from GOOGLE_OAUTH_CLIENT_ID in Config/Secrets.xcconfig.
                clientID: Bundle.main.object(forInfoDictionaryKey: "GoogleOAuthClientID") as? String,
                secretStore: secrets,
                authenticator: BrowserWebAuthenticator(router: .shared)),
            ai: AIController(secrets: secrets, preferences: preferences),
            storageLocation: location,
            keyProvider: DatabaseKeyProvider(store: secrets),
            previewContent: PreviewContent.fromLaunchArguments())
        if let locationError { environment.storageError = locationError }
        return environment
    }

    var privacyReport: PrivacyReport {
        PrivacyReport(account: account, aiProvider: aiProvider, storesEmailLocally: storageStatistics.storesEmail,
                      cloudFallback: preferencesStore.preferences.cloudFallback)
    }

    // MARK: - Local storage

    private func openStorage() {
        guard let storageLocation else { return }
        do {
            let database = try AppDatabase.open(at: storageLocation, keyProvider: keyProvider)
            self.database = database
            storageError = nil
            refreshStorageStatistics()
            mail.attach(database: database, fileStore: attachmentStore(for: database))
            ai.attach(database: database)
        } catch {
            database = nil
            storageError = error
            logger.error("Local storage unavailable: \(error.localizedDescription, privacy: .public)")
            mail.attach(database: nil, fileStore: nil)
            ai.attach(database: nil)
        }
    }

    /// Downloaded attachments, sealed with a subkey of the database key.
    private func attachmentStore(for database: AppDatabase) -> EncryptedFileStore? {
        do {
            let key = try keyProvider.existingOrNewKey()
            return EncryptedFileStore(directory: database.location.attachmentsDirectory, key: key.attachmentKey)
        } catch {
            dataControlError = "Attachments can't be opened: SlateMail couldn't read its encryption key. \(error.localizedDescription)"
            return nil
        }
    }

    func refreshStorageStatistics() {
        guard let database else {
            storageStatistics = .empty
            return
        }
        do {
            storageStatistics = try LocalDataManager(database: database).statistics()
        } catch {
            dataControlError = "Couldn't read storage statistics. \(error.localizedDescription)"
        }
    }

    /// Deletes summaries, extracted tasks, follow-ups and briefings. Email stays.
    func deleteAIGeneratedData() {
        guard let database else { return }
        do {
            try AIDataStore(database: database).deleteAll()
            dataControlError = nil
        } catch {
            dataControlError = "Couldn't delete AI-generated data. \(error.localizedDescription)"
        }
        refreshStorageStatistics()
    }

    /// Disconnects the account (revoking SlateMail's access), then erases the database, attachments, AI API keys and
    /// encryption key, and starts with a fresh empty store. Email on the provider's servers is not touched.
    func eraseAllLocalData() async {
        guard let storageLocation else { return }
        await mail.disconnect()
        do {
            try LocalDataManager.eraseAll(location: storageLocation, database: database, keyProvider: keyProvider)
            database = nil
            dataControlError = nil
        } catch {
            dataControlError = "Couldn't erase local data. \(error.localizedDescription)"
            // The pool may already be closed; reopen whatever remains (the key is destroyed last, so it still opens).
            database = nil
        }
        do {
            try ai.deleteAllAPIKeys()
        } catch {
            dataControlError = "Couldn't remove AI API keys from your Keychain. \(error.localizedDescription)"
        }
        openStorage()
    }

    /// Applies the appearance preference to the whole app, including menus, sheets and Settings.
    func applyAppearance() {
        switch preferencesStore.preferences.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
