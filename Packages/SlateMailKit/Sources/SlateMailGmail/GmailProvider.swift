import Foundation
import SlateMailDomain
import SlateMailEmail

/// `MailProvider` for Gmail, over the Gmail REST API. Read-only in Milestone 3.
public struct GmailProvider: MailProvider {
    /// Prefix for attachment IDs of small parts Gmail delivered inline (no `attachmentId`).
    static let inlinePartPrefix = "part:"
    static let metadataHeaders = ["From", "To", "Cc", "Subject", "Date", "Message-ID"]

    public let kind: EmailProviderKind = .gmail
    let client: GmailAPIClient

    public init(tokens: any AccessTokenProviding, session: URLSession = .shared,
                retryPolicy: RetryPolicy = .default, sleeper: any Sleeper = TaskSleeper()) {
        self.client = GmailAPIClient(session: session, tokens: tokens, retryPolicy: retryPolicy, sleeper: sleeper)
    }

    public func profile() async throws(MailProviderError) -> RemoteProfile {
        let profile: GmailProfile = try await client.get("profile")
        return RemoteProfile(emailAddress: profile.emailAddress, cursor: profile.historyId)
    }

    public func listFolders() async throws(MailProviderError) -> [RemoteFolder] {
        let list: GmailLabelList = try await client.get("labels")
        return (list.labels ?? [])
            .filter { !GmailLabels.stateLabels.contains($0.id) }
            .map { RemoteFolder(id: $0.id, name: GmailLabels.displayName(id: $0.id, name: $0.name), role: GmailLabels.role(for: $0.id)) }
    }

    public func listMessageIDs(_ query: MessageListQuery, pageToken: String?) async throws(MailProviderError) -> MessageIDPage {
        var items = [URLQueryItem(name: "maxResults", value: String(min(500, max(1, query.pageSize))))]
        var search: [String] = []
        if let after = query.receivedAfter { search.append("after:\(Int(after.timeIntervalSince1970))") }
        if let before = query.receivedBefore { search.append("before:\(Int(before.timeIntervalSince1970))") }
        if query.folderIDs.count > 1 {
            // labelIds combine with AND, so "any of" needs a search expression. Only system labels and categories have
            // stable search names; user labels are searched by display name, which SlateMail doesn't need yet.
            let terms = query.folderIDs.compactMap(Self.searchTerm)
            guard terms.count == query.folderIDs.count else {
                throw .invalidResponse("Listing several user labels at once isn't supported.")
            }
            search.append("{" + terms.joined(separator: " ") + "}")
        } else if let folder = query.folderIDs.first {
            items.append(URLQueryItem(name: "labelIds", value: folder))
        }
        if !search.isEmpty { items.append(URLQueryItem(name: "q", value: search.joined(separator: " "))) }
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        let list: GmailMessageList = try await client.get("messages", query: items)
        return MessageIDPage(ids: (list.messages ?? []).map(\.id), nextPageToken: list.nextPageToken)
    }

    public func fetchMessage(id: String, detail: MessageDetailLevel) async throws(MailProviderError) -> RemoteMessage {
        let message = try await rawMessage(id: id, detail: detail)
        return GmailMessageParser.parse(message, detail: detail)
    }

    public func changes(since cursor: String, pageToken: String?) async throws(MailProviderError) -> ChangePage {
        var items = [
            URLQueryItem(name: "startHistoryId", value: cursor),
            URLQueryItem(name: "maxResults", value: "500"),
        ]
        for type in ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"] {
            items.append(URLQueryItem(name: "historyTypes", value: type))
        }
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        let list: GmailHistoryList
        do {
            list = try await client.get("history", query: items)
        } catch .notFound {
            // Gmail keeps history for a limited time (typically about a week); older cursors return 404.
            throw .cursorExpired
        }
        return ChangePage(changes: Self.changes(from: list.history ?? []), nextPageToken: list.nextPageToken, cursor: list.historyId)
    }

    public func fetchAttachment(messageID: String, attachmentID: String) async throws(MailProviderError) -> Data {
        if attachmentID.hasPrefix(Self.inlinePartPrefix) {
            let partID = String(attachmentID.dropFirst(Self.inlinePartPrefix.count))
            let message = try await rawMessage(id: messageID, detail: .full)
            guard let part = message.payload.flatMap({ Self.findPart(partID, in: $0) }),
                  let encoded = part.body?.data, let data = MIME.base64URLDecode(encoded) else {
                throw .invalidResponse("The attachment's content couldn't be decoded.")
            }
            return data
        }
        let attachment: GmailAttachment = try await client.get("messages/\(messageID)/attachments/\(attachmentID)")
        guard let data = MIME.base64URLDecode(attachment.data) else {
            throw .invalidResponse("The attachment's content couldn't be decoded.")
        }
        return data
    }

    // MARK: Helpers

    private func rawMessage(id: String, detail: MessageDetailLevel) async throws(MailProviderError) -> GmailMessage {
        var items: [URLQueryItem]
        switch detail {
        case .full:
            items = [URLQueryItem(name: "format", value: "full")]
        case .metadata:
            items = [URLQueryItem(name: "format", value: "metadata")]
            items += Self.metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
        }
        return try await client.get("messages/\(id)", query: items)
    }

    /// Translates Gmail history records into provider-neutral changes, preserving order.
    static func changes(from history: [GmailHistory]) -> [MailChange] {
        var changes: [MailChange] = []
        for record in history {
            for event in record.messagesAdded ?? [] { changes.append(.added(messageID: event.message.id)) }
            for event in record.labelsAdded ?? [] {
                let labels = event.labelIds ?? []
                changes.append(.stateChanged(
                    messageID: event.message.id,
                    addedFolderIDs: GmailLabels.folderIDs(labels), removedFolderIDs: [],
                    isRead: labels.contains(GmailLabels.unread) ? false : nil,
                    isFlagged: labels.contains(GmailLabels.starred) ? true : nil))
            }
            for event in record.labelsRemoved ?? [] {
                let labels = event.labelIds ?? []
                changes.append(.stateChanged(
                    messageID: event.message.id,
                    addedFolderIDs: [], removedFolderIDs: GmailLabels.folderIDs(labels),
                    isRead: labels.contains(GmailLabels.unread) ? true : nil,
                    isFlagged: labels.contains(GmailLabels.starred) ? false : nil))
            }
            for event in record.messagesDeleted ?? [] { changes.append(.deleted(messageID: event.message.id)) }
        }
        return changes
    }

    static func findPart(_ partID: String, in part: GmailMessagePart) -> GmailMessagePart? {
        if part.partId == partID { return part }
        for child in part.parts ?? [] {
            if let found = findPart(partID, in: child) { return found }
        }
        return nil
    }

    /// Gmail search syntax for a system label or category ID; `nil` for user labels.
    static func searchTerm(_ id: String) -> String? {
        if id.hasPrefix("CATEGORY_") { return "category:" + id.dropFirst("CATEGORY_".count).lowercased() }
        switch id {
        case "INBOX": return "in:inbox"
        case "SENT": return "in:sent"
        case "DRAFT": return "in:drafts"
        case "TRASH": return "in:trash"
        case "SPAM": return "in:spam"
        case "IMPORTANT": return "is:important"
        case "STARRED": return "is:starred"
        case "UNREAD": return "is:unread"
        default: return nil
        }
    }
}
