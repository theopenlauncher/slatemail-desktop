import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem

enum MailboxKind: String, Hashable {
    case inbox, important, newsletters

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .important: "Important"
        case .newsletters: "Newsletters"
        }
    }

    var emptySymbol: String {
        switch self {
        case .inbox: "tray"
        case .important: "exclamationmark.circle"
        case .newsletters: "newspaper"
        }
    }

    var emptyMessage: String {
        switch self {
        case .inbox:
            "Connect an email account to see your inbox. SlateMail syncs recent mail to this Mac so it stays available offline."
        case .important:
            "Once an account is connected, messages Gmail marks as important appear here. AI-based importance arrives in a later milestone."
        case .newsletters:
            "Once an account is connected, messages in Gmail's Promotions and Updates categories are gathered here."
        }
    }

    /// Shown when the mailbox is synced but empty.
    var syncedEmptyMessage: String {
        switch self {
        case .inbox: "No mail from the last 30 days is in your inbox. Older mail can be loaded from Gmail."
        case .important: "No recent mail is marked important by Gmail."
        case .newsletters: "No recent mail is in Gmail's Promotions or Updates categories."
        }
    }
}

/// Message list + reading pane, in the Apple Mail arrangement.
struct MailboxView: View {
    let kind: MailboxKind
    @Environment(AppEnvironment.self) private var environment
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let content = environment.previewContent {
            PreviewMailboxView(kind: kind, content: content)
        } else if environment.account != nil {
            LiveMailboxView(kind: kind)
                .id(kind)
        } else {
            SlateEmptyState("No Account Connected", systemImage: kind.emptySymbol, message: kind.emptyMessage) {
                Button("Open Account Settings") {
                    navigation.settingsTab = .accounts
                    openSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SlateColor.canvas)
        }
    }
}

// MARK: - Live mail

private struct LiveMailboxView: View {
    let kind: MailboxKind
    @Environment(AppEnvironment.self) private var environment
    @Environment(NavigationModel.self) private var navigation
    @State private var model: MailboxModel
    @State private var selection: MessageSummary.ID?
    @FocusState private var isSearchFocused: Bool

    init(kind: MailboxKind) {
        self.kind = kind
        _model = State(initialValue: MailboxModel(kind: kind))
    }

    private struct ReloadKey: Hashable {
        let revision: Int
        let query: String
    }

    var body: some View {
        @Bindable var model = model
        let mail = environment.mail
        HSplitView {
            LiveMessageList(model: model, selection: $selection)
                .frame(minWidth: SlateLayout.listMinWidth, idealWidth: SlateLayout.listIdealWidth, maxWidth: 520)
            Group {
                if let selection {
                    MessageReaderView(messageID: selection)
                        .id(selection)
                } else {
                    SlateEmptyState("No Message Selected", systemImage: "envelope", message: "Select a message to read it.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(SlateColor.canvas)
                }
            }
            .frame(minWidth: SlateLayout.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search Mail on This Mac")
        .searchFocused($isSearchFocused)
        .task(id: ReloadKey(revision: mail.revision, query: model.trimmedQuery)) {
            model.reload(using: mail)
        }
        .onChange(of: navigation.searchRequest) { isSearchFocused = true }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    mail.syncNow()
                } label: {
                    Label("Get Mail", systemImage: "envelope.arrow.triangle.branch")
                }
                .help("Get new mail (⇧⌘N)")
                .disabled(!mail.canSync || mail.isSyncing)
            }
        }
    }
}

private struct LiveMessageList: View {
    let model: MailboxModel
    @Binding var selection: MessageSummary.ID?
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let mail = environment.mail
        List(selection: $selection) {
            if model.isSearching {
                Text("Results from all mail stored on this Mac")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
                    .selectionDisabled()
            }
            ForEach(model.messages) { message in
                MessageRow(message: message)
                    .tag(message.id)
                    .contextMenu {
                        Button("Copy Sender Address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.from.address, forType: .string)
                        }
                    }
            }
            if !model.isSearching, !model.messages.isEmpty {
                OlderMailRow(model: model)
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(SlateColor.surface)
        .safeAreaInset(edge: .top, spacing: 0) {
            SyncStatusBanner(status: mail.syncStatus)
        }
        .overlay { overlay(mail) }
    }

    @ViewBuilder
    private func overlay(_ mail: MailAccountController) -> some View {
        switch model.state {
        case .failed(let message):
            SlateErrorState("Couldn't Load Mail", message: "SlateMail couldn't read mail stored on this Mac.", detail: message) {
                model.reload(using: mail)
            }
        case .loading:
            ProgressView()
        case .loaded where model.messages.isEmpty:
            if model.isSearching {
                SlateEmptyState("No Results", systemImage: "magnifyingglass",
                                message: "No mail stored on this Mac matches “\(model.trimmedQuery)”.")
            } else if mail.isSyncing, mail.lastSynced == nil {
                VStack(spacing: SlateSpacing.m) {
                    ProgressView()
                    Text("Downloading your recent mail…")
                        .font(SlateFont.subheadline)
                        .foregroundStyle(SlateColor.textSecondary)
                }
            } else {
                SlateEmptyState("No Messages", systemImage: model.kind.emptySymbol, message: model.kind.syncedEmptyMessage) {
                    Button("Load Older Mail") { Task { await model.loadOlder(using: mail) } }
                        .disabled(!mail.canSync || model.isLoadingOlder)
                }
            }
        case .loaded:
            EmptyView()
        }
    }
}

private struct OlderMailRow: View {
    let model: MailboxModel
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let mail = environment.mail
        HStack {
            Spacer()
            if model.isLoadingOlder {
                ProgressView().controlSize(.small)
            } else if model.reachedEnd {
                Text("No older mail")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textTertiary)
            } else {
                VStack(spacing: SlateSpacing.xs) {
                    Button("Load Older Messages") { Task { await model.loadOlder(using: mail) } }
                        .disabled(!mail.canSync)
                    if let error = model.olderError {
                        Text(error)
                            .font(SlateFont.caption)
                            .foregroundStyle(SlateColor.danger)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, SlateSpacing.s)
    }
}

/// Offline / failure / sign-in notices above the message list. Hidden while things are fine.
private struct SyncStatusBanner: View {
    let status: MailAccountController.SyncStatus
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let text {
            HStack(spacing: SlateSpacing.s) {
                Image(systemName: SyncStatusText.symbol(status))
                    .foregroundStyle(SyncStatusText.tint(status))
                    .accessibilityHidden(true)
                Text(text)
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
                    .lineLimit(3)
                Spacer(minLength: 0)
                if case .needsReauthentication = status {
                    Button("Reconnect…") {
                        navigation.settingsTab = .accounts
                        openSettings()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, SlateSpacing.m)
            .padding(.vertical, SlateSpacing.s)
            .background(SlateColor.surfaceRaised)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .combine)
        }
    }

    private var text: String? {
        switch status {
        case .offline: "You're offline. Showing mail saved on this Mac."
        case .failed(let message, _): message
        case .needsReauthentication(let reason): reason
        default: nil
        }
    }
}

// MARK: - Design preview fixtures (DEBUG only)

private struct PreviewMailboxView: View {
    let kind: MailboxKind
    let content: PreviewContent
    @State private var selectedMessageID: MessageSummary.ID?

    var body: some View {
        let messages = content.messages(in: kind)
        HSplitView {
            PreviewMessageListView(kind: kind, messages: messages, digest: kind == .newsletters ? content.newsletterDigest : nil,
                                   modelName: content.modelName, selection: $selectedMessageID)
                .frame(minWidth: SlateLayout.listMinWidth, idealWidth: SlateLayout.listIdealWidth, maxWidth: 520)
            Group {
                if let id = selectedMessageID, let message = messages.first(where: { $0.id == id }) {
                    PreviewMessageDetailView(
                        message: message,
                        bodyText: content.bodies[id] ?? "",
                        summary: content.summaries[id],
                        modelName: content.modelName)
                } else {
                    SlateEmptyState("No Message Selected", systemImage: "envelope",
                                    message: "Select a message to read it.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(SlateColor.canvas)
                }
            }
            .frame(minWidth: SlateLayout.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: kind) { selectedMessageID = nil }
    }
}

private struct PreviewMessageListView: View {
    let kind: MailboxKind
    let messages: [MessageSummary]
    let digest: String?
    let modelName: String
    @Binding var selection: MessageSummary.ID?

    var body: some View {
        List(selection: $selection) {
            if let digest {
                AIContentBlock(title: "Newsletter Digest", modelName: modelName, locality: .onDevice) {
                    Text(digest)
                }
                .listRowSeparator(.hidden)
                .selectionDisabled()
                .padding(.vertical, SlateSpacing.xs)
            }
            ForEach(messages) { message in
                MessageRow(message: message)
                    .tag(message.id)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(SlateColor.surface)
        .overlay {
            if messages.isEmpty {
                SlateEmptyState("No Messages", systemImage: kind.emptySymbol, message: "This mailbox is empty.")
            }
        }
    }
}
