import AppKit
import Observation
import SwiftUI
import OSLog
import SlateMailDomain
import SlateMailPersistence
import SlateMailSecurity
import SlateMailSettings

/// Composition root. Owns long-lived services and the app-wide state features read from.
///
/// Later milestones add the database, sync engine and AI router here; features receive them
/// through the SwiftUI environment or initialisers, never through globals.
@MainActor
@Observable
final class AppEnvironment {
    let preferencesStore: PreferencesStore
    let launchAtLogin: LaunchAtLoginModel
    let navigation: NavigationModel

    /// The connected email account. Always `nil` until Gmail sign-in lands in Milestone 3.
    private(set) var account: ConnectedAccount?
    /// The user's selected AI provider. Always `nil` until provider configuration lands in Milestone 4.
    private(set) var aiProvider: SelectedAIProvider?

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
        storageLocation: AppDatabase.Location?,
        keyProvider: DatabaseKeyProvider,
        previewContent: PreviewContent? = nil
    ) {
        self.preferencesStore = preferencesStore
        self.launchAtLogin = launchAtLogin
        self.navigation = navigation
        self.storageLocation = storageLocation
        self.keyProvider = keyProvider
        self.previewContent = previewContent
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
        let environment = AppEnvironment(
            preferencesStore: PreferencesStore(),
            launchAtLogin: LaunchAtLoginModel(controller: SystemLaunchAtLogin()),
            storageLocation: location,
            keyProvider: DatabaseKeyProvider(store: KeychainSecretStore()),
            previewContent: PreviewContent.fromLaunchArguments())
        if let locationError { environment.storageError = locationError }
        return environment
    }

    var privacyReport: PrivacyReport {
        PrivacyReport(account: account, aiProvider: aiProvider, storesEmailLocally: storageStatistics.storesEmail)
    }

    // MARK: - Local storage

    private func openStorage() {
        guard let storageLocation else { return }
        do {
            database = try AppDatabase.open(at: storageLocation, keyProvider: keyProvider)
            storageError = nil
            refreshStorageStatistics()
        } catch {
            database = nil
            storageError = error
            logger.error("Local storage unavailable: \(error.localizedDescription, privacy: .public)")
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

    /// Erases the database, attachments and encryption key, then starts with a fresh empty store.
    /// Nothing on the email provider's servers is touched.
    func eraseAllLocalData() {
        guard let storageLocation else { return }
        do {
            try LocalDataManager.eraseAll(location: storageLocation, database: database, keyProvider: keyProvider)
            database = nil
            dataControlError = nil
        } catch {
            dataControlError = "Couldn't erase local data. \(error.localizedDescription)"
            // The pool may already be closed; reopen whatever remains (the key is destroyed last, so it still opens).
            database = nil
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
