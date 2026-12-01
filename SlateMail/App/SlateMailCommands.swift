import SwiftUI
import SlateMailDomain
import SlateMailSettings

struct SlateMailCommands: Commands {
    let navigation: NavigationModel
    let preferences: PreferencesStore
    let mail: MailAccountController

    var body: some Commands {
        CommandMenu("Mailbox") {
            Button("Get New Mail") { mail.syncNow() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!mail.canSync || mail.isSyncing)
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Mail…") {
                if navigation.selection.mailbox == nil { navigation.selection = .inbox }
                navigation.searchRequest += 1
            }
            .keyboardShortcut("f", modifiers: .command)
        }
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
