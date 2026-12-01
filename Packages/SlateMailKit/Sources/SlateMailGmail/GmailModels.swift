import Foundation

// Decodable shapes of the Gmail REST API v1 responses SlateMail uses.
// https://developers.google.com/workspace/gmail/api/reference/rest

struct GmailProfile: Decodable, Sendable {
    let emailAddress: String
    let historyId: String
}

struct GmailLabelList: Decodable, Sendable {
    let labels: [GmailLabel]?
}

struct GmailLabel: Decodable, Sendable {
    let id: String
    let name: String
    let type: String?
}

struct GmailMessageList: Decodable, Sendable {
    struct Ref: Decodable, Sendable {
        let id: String
        let threadId: String?
    }

    let messages: [Ref]?
    let nextPageToken: String?
}

struct GmailHeader: Decodable, Sendable, Equatable {
    let name: String
    let value: String
}

struct GmailPartBody: Decodable, Sendable, Equatable {
    let attachmentId: String?
    let size: Int?
    let data: String?
}

final class GmailMessagePart: Decodable, Sendable {
    let partId: String?
    let mimeType: String?
    let filename: String?
    let headers: [GmailHeader]?
    let body: GmailPartBody?
    let parts: [GmailMessagePart]?

    init(partId: String?, mimeType: String?, filename: String?, headers: [GmailHeader]?, body: GmailPartBody?, parts: [GmailMessagePart]?) {
        self.partId = partId
        self.mimeType = mimeType
        self.filename = filename
        self.headers = headers
        self.body = body
        self.parts = parts
    }

    func header(_ name: String) -> String? {
        headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

struct GmailMessage: Decodable, Sendable {
    let id: String
    let threadId: String?
    let labelIds: [String]?
    let snippet: String?
    let historyId: String?
    /// Milliseconds since 1970, as a string.
    let internalDate: String?
    let payload: GmailMessagePart?
}

struct GmailHistoryList: Decodable, Sendable {
    let history: [GmailHistory]?
    let nextPageToken: String?
    let historyId: String
}

struct GmailHistory: Decodable, Sendable {
    struct MessageRef: Decodable, Sendable {
        let id: String
        let threadId: String?
        let labelIds: [String]?
    }

    struct MessageEvent: Decodable, Sendable {
        let message: MessageRef
    }

    struct LabelEvent: Decodable, Sendable {
        let message: MessageRef
        let labelIds: [String]?
    }

    let id: String
    let messagesAdded: [MessageEvent]?
    let messagesDeleted: [MessageEvent]?
    let labelsAdded: [LabelEvent]?
    let labelsRemoved: [LabelEvent]?
}

struct GmailAttachment: Decodable, Sendable {
    let size: Int?
    let data: String
}

/// `{"error": {"code": 403, "message": "...", "errors": [{"reason": "rateLimitExceeded"}]}}`
struct GmailErrorEnvelope: Decodable, Sendable {
    struct Detail: Decodable, Sendable {
        let reason: String?
    }

    struct Body: Decodable, Sendable {
        let code: Int?
        let message: String?
        let status: String?
        let errors: [Detail]?
    }

    let error: Body
}
