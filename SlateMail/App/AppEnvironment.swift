import AppKit
import Observation
import SwiftUI
import SlateMailDomain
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

    /// DEBUG-only fixture content for reviewing layouts. `nil` in normal use and in every release build.
    let previewContent: PreviewContent?

    init(
        preferencesStore: PreferencesStore,
        launchAtLogin: LaunchAtLoginModel,
        navigation: NavigationModel = NavigationModel(),
        previewContent: PreviewContent? = nil
    ) {
        self.preferencesStore = preferencesStore
        self.launchAtLogin = launchAtLogin
        self.navigation = navigation
        self.previewContent = previewContent
    }

    static func live() -> AppEnvironment {
        AppEnvironment(
            preferencesStore: PreferencesStore(),
            launchAtLogin: LaunchAtLoginModel(controller: SystemLaunchAtLogin()),
            previewContent: PreviewContent.fromLaunchArguments())
    }

    var privacyReport: PrivacyReport {
        PrivacyReport(account: account, aiProvider: aiProvider, storesEmailLocally: false)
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
