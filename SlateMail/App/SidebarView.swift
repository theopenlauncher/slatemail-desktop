import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

struct SidebarView: View {
    @Binding var selection: SidebarDestination
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        List(selection: Binding(get: { selection }, set: { if let new = $0 { selection = new } })) {
            row(.briefing)
            Section("Mail") {
                row(.inbox)
                row(.important)
                row(.newsletters)
            }
            Section("Organise") {
                row(.tasks)
                row(.followUps)
            }
            Section {
                row(.assistant)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarStatusFooter()
        }
    }

    private func row(_ destination: SidebarDestination) -> some View {
        Label(destination.title, systemImage: destination.systemImage)
            .badge(unreadCount(for: destination))
            .tag(destination)
    }

    /// Unread messages among the mail synced to this Mac (or the preview fixtures).
    private func unreadCount(for destination: SidebarDestination) -> Int {
        guard let kind = destination.mailbox else { return 0 }
        if let content = environment.previewContent {
            return content.messages(in: kind).filter { !$0.isRead }.count
        }
        return environment.mail.unreadCounts[kind] ?? 0
    }
}

/// Account and sync status, in the spirit of Mail's activity area.
private struct SidebarStatusFooter: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                navigation.settingsTab = .accounts
                openSettings()
            } label: {
                HStack(spacing: SlateSpacing.s) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title)
                            .font(SlateFont.caption.weight(.medium))
                        Text(subtitle)
                            .font(SlateFont.caption)
                            .foregroundStyle(SlateColor.textSecondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, SlateSpacing.l)
            .padding(.vertical, SlateSpacing.s)
            .help("Open Account Settings")
            .accessibilityHint("Opens account settings")
        }
    }

    private var title: String {
        if let account = environment.account { return account.emailAddress }
        return environment.previewContent == nil ? "No account connected" : "Preview account"
    }

    private var subtitle: String {
        if environment.account == nil {
            return environment.previewContent == nil ? "Set up in Settings → Accounts" : "Not syncing"
        }
        return SyncStatusText.short(environment.mail.syncStatus)
    }

    private var statusColor: Color {
        environment.account == nil ? SlateColor.textTertiary : SyncStatusText.tint(environment.mail.syncStatus)
    }
}
