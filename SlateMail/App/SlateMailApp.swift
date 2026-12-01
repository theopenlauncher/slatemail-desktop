import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

@main
struct SlateMailApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment = AppEnvironment.live()

    var body: some Scene {
        Window("SlateMail", id: "main") {
            RootView()
                .environment(environment)
                .environment(environment.navigation)
                .environment(environment.preferencesStore)
                .frame(minWidth: SlateLayout.windowMinWidth, minHeight: SlateLayout.windowMinHeight)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            SlateMailCommands(navigation: environment.navigation, preferences: environment.preferencesStore, mail: environment.mail)
        }

        Settings {
            SettingsView()
                .environment(environment)
                .environment(environment.navigation)
                .environment(environment.preferencesStore)
        }
    }
}
