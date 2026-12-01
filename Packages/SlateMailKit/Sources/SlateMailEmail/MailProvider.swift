import Foundation
import SlateMailDomain

/// An email provider SlateMail can sync with. Gmail implements it in Milestone 3; Outlook, iCloud and IMAP in Milestone 8.
///
/// Every method only *reads*. State-changing operations (archive, delete, move, send) are deliberately absent:
/// they arrive in a later milestone, behind explicit user approval.
public protocol MailProvider: Sendable {
    var kind: EmailProviderKind { get }

    /// The signed-in mailbox and its current change cursor (for Gmail, the `historyId`).
    func profile() async throws(MailProviderError) -> RemoteProfile

    /// Every folder or label in the mailbox.
    func listFolders() async throws(MailProviderError) -> [RemoteFolder]

    /// One page of message IDs matching `query`, newest first.
    func listMessageIDs(_ query: MessageListQuery, pageToken: String?) async throws(MailProviderError) -> MessageIDPage

    /// A single message, with or without its body.
    func fetchMessage(id: String, detail: MessageDetailLevel) async throws(MailProviderError) -> RemoteMessage

    /// One page of changes since `cursor`. Throws `.cursorExpired` when the provider no longer has history that old.
    func changes(since cursor: String, pageToken: String?) async throws(MailProviderError) -> ChangePage

    /// Raw attachment bytes.
    func fetchAttachment(messageID: String, attachmentID: String) async throws(MailProviderError) -> Data
}

public struct RemoteProfile: Sendable, Equatable {
    public var emailAddress: String
    public var cursor: String

    public init(emailAddress: String, cursor: String) {
        self.emailAddress = emailAddress
        self.cursor = cursor
    }
}

public enum FolderRole: String, Sendable, Equatable {
    case inbox, sent, drafts, trash, spam, archive, label
}

public struct RemoteFolder: Sendable, Equatable {
    public var id: String
    public var name: String
    public var role: FolderRole

    public init(id: String, name: String, role: FolderRole) {
        self.id = id
        self.name = name
        self.role = role
    }
}

public struct MessageListQuery: Sendable, Equatable {
    /// Only messages received on or after this date.
    public var receivedAfter: Date?
    /// Only messages received before this date.
    public var receivedBefore: Date?
    /// Only messages in any of these provider folder IDs. Empty means the whole mailbox (excluding spam and trash).
    public var folderIDs: [String]
    public var pageSize: Int

    public init(receivedAfter: Date? = nil, receivedBefore: Date? = nil, folderIDs: [String] = [], pageSize: Int = 500) {
        self.receivedAfter = receivedAfter
        self.receivedBefore = receivedBefore
        self.folderIDs = folderIDs
        self.pageSize = pageSize
    }
}

public struct MessageIDPage: Sendable, Equatable {
    public var ids: [String]
    public var nextPageToken: String?

    public init(ids: [String], nextPageToken: String?) {
        self.ids = ids
        self.nextPageToken = nextPageToken
    }
}

public enum MessageDetailLevel: Sendable {
    /// Headers, labels and snippet only.
    case metadata
    /// Everything, including decoded bodies and attachment metadata.
    case full
}

public struct RemoteAttachment: Sendable, Equatable {
    /// Provider identifier used to download the bytes.
    public var id: String
    public var filename: String
    public var mimeType: String
    public var byteCount: Int

    public init(id: String, filename: String, mimeType: String, byteCount: Int) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.byteCount = byteCount
    }
}

public struct RemoteMessageBody: Sendable, Equatable {
    public var text: String?
    public var html: String?
    public var attachments: [RemoteAttachment]
    /// Human-readable descriptions of parts that couldn't be decoded. Empty for a clean message.
    public var issues: [String]

    public init(text: String?, html: String?, attachments: [RemoteAttachment], issues: [String]) {
        self.text = text
        self.html = html
        self.attachments = attachments
        self.issues = issues
    }
}

public struct RemoteMessage: Sendable, Equatable {
    public var id: String
    public var threadID: String
    /// Provider folder/label IDs, excluding the read and flagged state (see `isRead`, `isFlagged`).
    public var folderIDs: [String]
    public var isRead: Bool
    public var isFlagged: Bool
    public var date: Date
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var subject: String
    public var snippet: String
    public var rfc822MessageID: String?
    public var cursor: String?
    /// `nil` for a metadata-only fetch.
    public var body: RemoteMessageBody?
    /// Header-level problems (unparseable addresses, missing date). Combined with `body.issues` when stored.
    public var issues: [String]

    public init(id: String, threadID: String, folderIDs: [String], isRead: Bool, isFlagged: Bool, date: Date,
                from: EmailAddress, to: [EmailAddress], cc: [EmailAddress], subject: String, snippet: String,
                rfc822MessageID: String?, cursor: String?, body: RemoteMessageBody?, issues: [String] = []) {
        self.id = id
        self.threadID = threadID
        self.folderIDs = folderIDs
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.date = date
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.snippet = snippet
        self.rfc822MessageID = rfc822MessageID
        self.cursor = cursor
        self.body = body
        self.issues = issues
    }
}

public enum MailChange: Sendable, Equatable {
    case added(messageID: String)
    case deleted(messageID: String)
    case stateChanged(messageID: String, addedFolderIDs: [String], removedFolderIDs: [String], isRead: Bool?, isFlagged: Bool?)
}

public struct ChangePage: Sendable, Equatable {
    public var changes: [MailChange]
    public var nextPageToken: String?
    /// The cursor to store once every page has been applied.
    public var cursor: String

    public init(changes: [MailChange], nextPageToken: String?, cursor: String) {
        self.changes = changes
        self.nextPageToken = nextPageToken
        self.cursor = cursor
    }
}

/// Every failure a provider can report. Descriptions never include email content.
public enum MailProviderError: Error, Equatable, Sendable, LocalizedError {
    /// The Mac is offline.
    case offline
    /// A transient network failure that persisted after retries.
    case network(String)
    /// The stored sign-in no longer works. The user must connect the account again.
    case reauthenticationRequired(String)
    /// The provider kept rate-limiting or failing after every retry.
    case unavailable(status: Int)
    /// The change cursor is too old; a full resync is needed.
    case cursorExpired
    case notFound
    /// The account doesn't grant a permission SlateMail needs.
    case forbidden(String)
    case server(status: Int, message: String)
    /// The provider's response couldn't be understood.
    case invalidResponse(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .offline:
            "You're offline. SlateMail will sync when your Mac reconnects."
        case .network(let detail):
            "SlateMail couldn't reach your mail provider. \(detail)"
        case .reauthenticationRequired(let reason):
            reason
        case .unavailable(let status):
            "Your mail provider is busy or unavailable right now (HTTP \(status)). SlateMail will try again later."
        case .cursorExpired:
            "Your local mail is too far out of date to update incrementally."
        case .notFound:
            "The message no longer exists on the server."
        case .forbidden(let message):
            "Your mail provider refused the request: \(message)"
        case .server(let status, let message):
            "Your mail provider returned an error (HTTP \(status)): \(message)"
        case .invalidResponse(let detail):
            "SlateMail couldn't understand the response from your mail provider. \(detail)"
        case .cancelled:
            "The request was cancelled."
        }
    }

    /// Whether the failure means "try again later" rather than "something needs fixing".
    public var isTransient: Bool {
        switch self {
        case .offline, .network, .unavailable: true
        default: false
        }
    }
}
