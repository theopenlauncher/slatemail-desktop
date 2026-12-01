import Observation
import SwiftUI
import SlateMailDomain

/// Sidebar destinations. Order and shortcuts are specified in DESIGN.md §3–4.
enum SidebarDestination: String, CaseIterable, Identifiable, Hashable {
    case briefing, inbox, important, newsletters, tasks, followUps, assistant

    var id: String { rawValue }

    var title: String {
        switch self {
        case .briefing: "Briefing"
        case .inbox: "Inbox"
        case .important: "Important"
        case .newsletters: "Newsletters"
        case .tasks: "Tasks"
        case .followUps: "Follow-ups"
        case .assistant: "Assistant"
        }
    }

    var systemImage: String {
        switch self {
        case .briefing: "sun.horizon"
        case .inbox: "tray"
        case .important: "exclamationmark.circle"
        case .newsletters: "newspaper"
        case .tasks: "checklist"
        case .followUps: "arrowshape.turn.up.backward.badge.clock"
        case .assistant: "bubble.left.and.text.bubble.right"
        }
    }

    /// ⌘1 … ⌘7
    var shortcut: KeyEquivalent {
        KeyEquivalent(Character(String((Self.allCases.firstIndex(of: self) ?? 0) + 1)))
    }

    var mailbox: MailboxKind? {
        switch self {
        case .inbox: .inbox
        case .important: .important
        case .newsletters: .newsletters
        default: nil
        }
    }
}

enum SettingsTab: String, Hashable {
    case general, accounts, ai, briefing, privacy
}

/// Window-level navigation state shared by the sidebar, menus and cross-screen links.
@MainActor
@Observable
final class NavigationModel {
    var selection: SidebarDestination = .briefing
    var settingsTab: SettingsTab = .general
    /// Incremented by Find (⌘F); the visible mailbox focuses its search field.
    var searchRequest = 0
}
