import Foundation

public struct EmailAddress: Hashable, Codable, Sendable {
    public let name: String?
    public let address: String

    public init(name: String? = nil, address: String) {
        self.name = name
        self.address = address
    }

    /// The best human-readable label: the display name when present, otherwise the address.
    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return address
    }
}

/// The fields needed to render a message in a list.
public struct MessageSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public let threadID: String
    public let from: EmailAddress
    public let subject: String
    public let snippet: String
    public let date: Date
    public var isRead: Bool
    public var isFlagged: Bool
    public let hasAttachments: Bool

    public init(
        id: String, threadID: String, from: EmailAddress, subject: String, snippet: String,
        date: Date, isRead: Bool, isFlagged: Bool, hasAttachments: Bool
    ) {
        self.id = id
        self.threadID = threadID
        self.from = from
        self.subject = subject
        self.snippet = snippet
        self.date = date
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
    }

    /// Subject shown in the UI; never empty.
    public var displaySubject: String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(No Subject)" : trimmed
    }
}
