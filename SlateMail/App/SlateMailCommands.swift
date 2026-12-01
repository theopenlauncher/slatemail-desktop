import SwiftUI
import SlateMailDomain
import SlateMailSettings

struct SlateMailCommands: Commands {
    let navigation: NavigationModel
    let preferences: PreferencesStore

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            ForEach(SidebarDestination.allCases) { destination in
                Button(destination.title) { navigation.selection = destination }
                    .keyboardShortcut(destination.shortcut, modifiers: .command)
            }
            Divider()
            Button(preferences.preferences.showsAssistantPanel ? "Hide Assistant Panel" : "Show Assistant Panel") {
                preferences.preferences.showsAssistantPanel.toggle()
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            Divider()
        }
    }
}
