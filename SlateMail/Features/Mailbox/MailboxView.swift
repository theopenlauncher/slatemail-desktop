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
            "Once an account is connected and an AI model is set up, messages SlateMail identifies as important appear here."
        case .newsletters:
            "Once an account is connected, newsletters and promotions are gathered here, with an optional AI digest."
        }
    }
}

/// Message list + reading pane, in the Apple Mail arrangement.
struct MailboxView: View {
    let kind: MailboxKind
    @Environment(AppEnvironment.self) private var environment
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    @State private var selectedMessageID: MessageSummary.ID?

    var body: some View {
        if let content = environment.previewContent {
            let messages = content.messages(in: kind)
            HSplitView {
                MessageListView(kind: kind, messages: messages, digest: kind == .newsletters ? content.newsletterDigest : nil,
                                modelName: content.modelName, selection: $selectedMessageID)
                    .frame(minWidth: SlateLayout.listMinWidth, idealWidth: SlateLayout.listIdealWidth, maxWidth: 520)
                Group {
                    if let id = selectedMessageID, let message = messages.first(where: { $0.id == id }) {
                        MessageDetailView(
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

private struct MessageListView: View {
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
                    .contextMenu {
                        Button("Copy Sender Address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.from.address, forType: .string)
                        }
                    }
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
