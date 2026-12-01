import QuickLook
import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem
import SlateMailEmail
import SlateMailPersistence

/// Reading pane for a stored message: header, notices, attachments, then the original body.
/// Bodies stored as metadata only are downloaded when the message is opened.
struct MessageReaderView: View {
    let messageID: String
    @Environment(AppEnvironment.self) private var environment

    private enum Phase: Equatable {
        case loading
        case missing
        case downloading
        case failed(String)
        case ready
    }

    @State private var phase: Phase = .loading
    @State private var message: MessageRecord?
    @State private var attachments: [AttachmentRecord] = []
    @State private var allowsRemoteImages = false

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView()
            case .missing:
                SlateEmptyState("Message Unavailable", systemImage: "envelope.badge.shield.half.filled",
                                message: "This message is no longer stored on this Mac. It may have been deleted in Gmail.")
            case .downloading:
                VStack(spacing: SlateSpacing.m) {
                    ProgressView()
                    Text("Downloading message…")
                        .font(SlateFont.subheadline)
                        .foregroundStyle(SlateColor.textSecondary)
                }
            case .failed(let detail):
                SlateErrorState("Couldn't Download Message",
                                message: "This message's content isn't stored on this Mac yet, and it couldn't be downloaded.",
                                detail: detail) {
                    Task { await load(downloadIfNeeded: true) }
                }
            case .ready:
                if let message { content(message) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SlateColor.canvas)
        .task(id: environment.mail.revision) { await load(downloadIfNeeded: phase == .loading) }
    }

    @ViewBuilder
    private func content(_ message: MessageRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SlateSpacing.m) {
                    MessageHeaderView(message: message)
                    if let issues = message.parseIssues {
                        NoticeRow(symbol: "exclamationmark.triangle", tint: SlateColor.warning,
                                  text: "Part of this message couldn't be read correctly.", detail: issues)
                    }
                    if !attachments.isEmpty {
                        AttachmentStrip(attachments: attachments)
                    }
                    if let html = message.bodyHTML, !allowsRemoteImages, SafeHTMLDocument.referencesRemoteContent(html) {
                        RemoteContentNotice { allowsRemoteImages = true }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SlateSpacing.xl)
                .padding(.vertical, SlateSpacing.l)
            Divider()
            if let html = message.bodyHTML {
                HTMLMessageView(html: html, allowsRemoteImages: allowsRemoteImages)
            } else {
                ScrollView {
                    Text(message.bodyText ?? message.snippet)
                        .font(SlateFont.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: SlateLayout.readableWidth, alignment: .leading)
                        .padding(SlateSpacing.xl)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func load(downloadIfNeeded: Bool) async {
        let mail = environment.mail
        guard let store = mail.mailStoreForReading else {
            phase = .failed("Local storage is unavailable.")
            return
        }
        do {
            guard let record = try store.message(id: messageID) else {
                phase = .missing
                return
            }
            if record.bodyState == .metadataOnly {
                guard downloadIfNeeded else { return }
                phase = .downloading
                do {
                    try await mail.loadFullMessage(providerMessageID: record.providerMessageID)
                } catch {
                    phase = .failed(error.localizedDescription)
                    return
                }
                guard let full = try store.message(id: messageID) else {
                    phase = .missing
                    return
                }
                message = full
            } else {
                message = record
            }
            attachments = try store.attachments(messageID: messageID)
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

private struct MessageHeaderView: View {
    let message: MessageRecord

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.s) {
            Text(message.summary.displaySubject)
                .font(SlateFont.title)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                    Text(message.from.displayName)
                        .font(SlateFont.headline)
                    Text(message.from.address)
                        .font(SlateFont.caption)
                        .foregroundStyle(SlateColor.textSecondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
            recipients("To", message.to)
            recipients("Cc", message.cc)
        }
    }

    @ViewBuilder
    private func recipients(_ label: String, _ addresses: [EmailAddress]) -> some View {
        if !addresses.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.xs) {
                Text(label)
                    .foregroundStyle(SlateColor.textTertiary)
                Text(addresses.map(Self.format).joined(separator: ", "))
                    .foregroundStyle(SlateColor.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            .font(SlateFont.caption)
        }
    }

    private static func format(_ address: EmailAddress) -> String {
        guard let name = address.name else { return address.address }
        return "\(name) <\(address.address)>"
    }
}

private struct NoticeRow: View {
    let symbol: String
    let tint: Color
    let text: String
    let detail: String?
    @State private var showsDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.xs) {
            HStack(spacing: SlateSpacing.s) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(text)
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
                if detail != nil {
                    Button(showsDetail ? "Hide Details" : "Details") { showsDetail.toggle() }
                        .buttonStyle(.link)
                        .font(SlateFont.caption)
                }
            }
            if let detail, showsDetail {
                Text(detail)
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
                    .textSelection(.enabled)
            }
        }
        .padding(SlateSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SlateColor.surfaceRaised, in: RoundedRectangle(cornerRadius: SlateRadius.medium, style: .continuous))
    }
}

private struct RemoteContentNotice: View {
    let load: () -> Void

    var body: some View {
        HStack(spacing: SlateSpacing.s) {
            Image(systemName: "photo.badge.exclamationmark")
                .foregroundStyle(SlateColor.textSecondary)
                .accessibilityHidden(true)
            Text("Remote images are blocked to protect your privacy. Loading them can tell the sender when and where you read this.")
                .font(SlateFont.caption)
                .foregroundStyle(SlateColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: SlateSpacing.s)
            Button("Load Remote Images", action: load)
                .controlSize(.small)
        }
        .padding(SlateSpacing.s)
        .background(SlateColor.surfaceRaised, in: RoundedRectangle(cornerRadius: SlateRadius.medium, style: .continuous))
    }
}

/// Attachment chips. Nothing is downloaded until a chip is opened; the decrypted copy shown in Quick Look is deleted
/// when the preview closes.
private struct AttachmentStrip: View {
    let attachments: [AttachmentRecord]
    @Environment(AppEnvironment.self) private var environment
    @State private var previewURL: URL?
    @State private var openingID: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SlateSpacing.s) {
                    ForEach(attachments, id: \.id) { attachment in
                        Button {
                            Task { await open(attachment) }
                        } label: {
                            HStack(spacing: SlateSpacing.xs) {
                                if openingID == attachment.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: attachment.downloadedAt == nil ? "paperclip" : "doc")
                                        .accessibilityHidden(true)
                                }
                                Text(attachment.filename)
                                    .lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))
                                    .foregroundStyle(SlateColor.textSecondary)
                            }
                            .font(SlateFont.caption)
                        }
                        .buttonStyle(.bordered)
                        .disabled(openingID != nil)
                        .help("Open \(attachment.filename) in Quick Look")
                        .accessibilityLabel("Attachment \(attachment.filename)")
                        .accessibilityHint("Downloads if needed and opens a preview")
                    }
                }
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.danger)
            }
        }
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { old, _ in
            if let old { discard(old) }
        }
        .onDisappear {
            if let previewURL { discard(previewURL) }
        }
    }

    private func open(_ attachment: AttachmentRecord) async {
        openingID = attachment.id
        errorMessage = nil
        defer { openingID = nil }
        do {
            previewURL = try await environment.mail.openAttachment(id: attachment.id)
        } catch {
            errorMessage = "Couldn't open \(attachment.filename). \(error.localizedDescription)"
        }
    }

    private func discard(_ url: URL) {
        do {
            try environment.mail.discardAttachmentCopy(url)
        } catch {
            errorMessage = "A temporary copy couldn't be deleted. It will be removed when SlateMail next starts. \(error.localizedDescription)"
        }
    }
}
