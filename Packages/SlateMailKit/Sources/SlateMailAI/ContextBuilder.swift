import Foundation
import SlateMailDomain
import SlateMailPersistence

/// Where the context builder reads mail from. AI only ever reads email stored on this Mac.
public protocol ContextMessageSource: Sendable {
    func messages(ids: [String]) throws -> [MessageRecord]
    func messages(threadID: String) throws -> [MessageRecord]
    /// Full-text matches, best first.
    func searchMessageIDs(_ text: String, limit: Int) throws -> [String]
    /// Newest first.
    func recentMessageIDs(folderID: String?, limit: Int) throws -> [String]
}

extension MailStore: ContextMessageSource {
    public func recentMessageIDs(folderID: String?, limit: Int) throws -> [String] {
        try messageSummaries(folderID: folderID, limit: limit).map(\.id)
    }
}

/// Which stored messages a request is about, in priority order.
public enum ContextSelection: Sendable, Equatable {
    case messages([String])
    /// The whole thread, newest message first (it gets the budget first).
    case thread(String)
    /// Full-text matches for a question, best match first.
    case search(String, limit: Int)
    case recent(folderID: String?, limit: Int)
}

/// Rough token counting. Runtimes use different tokenizers and SlateMail ships none, so this deliberately
/// over-estimates for English (about 3.5 characters per token) and leaves headroom in every budget.
public enum TokenEstimator {
    public static let charactersPerToken = 3.5

    public static func estimate(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return Int((Double(text.unicodeScalars.count) / charactersPerToken).rounded(.up))
    }

    static func characters(forTokens tokens: Int) -> Int {
        Int(Double(tokens) * charactersPerToken)
    }
}

/// Email content assembled for a prompt, within a token budget, with a ref for each message so answers can cite it.
public struct PromptContext: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public enum Body: String, Sendable, Equatable {
            /// The whole (quote-stripped) body fits.
            case complete
            /// Cut to fit the budget.
            case truncated
            /// Only the provider's preview snippet is stored locally (body not downloaded yet).
            case snippetOnly
            /// No room for any body text.
            case omitted
        }

        /// The citation key in the prompt, e.g. "M1".
        public let reference: String
        public let messageID: String
        public let threadID: String
        public let body: Body
    }

    /// The rendered context, ready to place in a prompt.
    public let text: String
    public let entries: [Entry]
    /// Messages selected but left out because even their headers didn't fit.
    public let omittedMessageIDs: [String]
    public let estimatedTokens: Int
    public let manifest: AIContentManifest

    public var references: Set<String> { Set(entries.map(\.reference)) }

    /// The stored message a ref points to, or `nil` for a ref that wasn't in this context.
    public func messageID(forReference reference: String) -> String? {
        entries.first { $0.reference == reference }?.messageID
    }
}

/// Builds bounded, citable prompt context from mail stored on this Mac (ARCHITECTURE.md §9).
public struct ContextBuilder: Sendable {
    public struct Budget: Sendable, Equatable {
        /// Upper bound for the whole context, in estimated tokens.
        public var totalTokens: Int
        /// No single message body may use more than this.
        public var maxTokensPerMessage: Int
        /// At most this many messages are considered.
        public var maxMessages: Int

        public init(totalTokens: Int, maxTokensPerMessage: Int = 1_500, maxMessages: Int = 30) {
            self.totalTokens = max(0, totalTokens)
            self.maxTokensPerMessage = max(0, maxTokensPerMessage)
            self.maxMessages = max(0, maxMessages)
        }
    }

    private let source: any ContextMessageSource

    public init(source: any ContextMessageSource) {
        self.source = source
    }

    public func build(_ selection: ContextSelection, budget: Budget) throws -> PromptContext {
        let records = try candidates(selection, limit: budget.maxMessages)
        return Self.assemble(records, budget: budget)
    }

    private func candidates(_ selection: ContextSelection, limit: Int) throws -> [MessageRecord] {
        switch selection {
        case .messages(let ids):
            return try source.messages(ids: Array(ids.prefix(limit)))
        case .thread(let threadID):
            return Array(try source.messages(threadID: threadID).reversed().prefix(limit))
        case .search(let text, let searchLimit):
            return try source.messages(ids: try source.searchMessageIDs(text, limit: min(searchLimit, limit)))
        case .recent(let folderID, let recentLimit):
            return try source.messages(ids: try source.recentMessageIDs(folderID: folderID, limit: min(recentLimit, limit)))
        }
    }

    // MARK: Assembly

    private struct Draft {
        let record: MessageRecord
        let reference: String
        let header: String
        let fullBody: String
        let isSnippet: Bool
        var allowedBodyTokens = 0
    }

    static func assemble(_ records: [MessageRecord], budget: Budget) -> PromptContext {
        // 1. Headers, in priority order, while they fit. A message without its header can't be cited, so it's omitted.
        var drafts: [Draft] = []
        var omitted: [String] = []
        var used = 0
        for record in records {
            let reference = "M\(drafts.count + 1)"
            let header = renderHeader(record, reference: reference)
            let cost = TokenEstimator.estimate(header + "\n" + closingTag + "\n")
            guard used + cost <= budget.totalTokens else {
                omitted.append(record.id)
                continue
            }
            used += cost
            let stored = record.bodyText.map(cleanBody) ?? ""
            let isSnippet = stored.isEmpty
            let body = isSnippet ? collapseWhitespace(record.snippet) : stored
            drafts.append(Draft(record: record, reference: reference, header: header, fullBody: body, isSnippet: isSnippet))
        }

        // 2. Share the remaining budget across bodies: short bodies take what they need, long ones split the rest.
        var remaining = budget.totalTokens - used
        let order = drafts.indices.sorted { TokenEstimator.estimate(drafts[$0].fullBody) < TokenEstimator.estimate(drafts[$1].fullBody) }
        for (position, index) in order.enumerated() {
            let fairShare = remaining / max(1, order.count - position)
            // +1: the newline before the body and escaping slack (see rendering below).
            let need = drafts[index].fullBody.isEmpty ? 0 : TokenEstimator.estimate(drafts[index].fullBody) + 1
            let allowed = min(need, fairShare, budget.maxTokensPerMessage + 1)
            drafts[index].allowedBodyTokens = allowed
            remaining -= allowed
        }

        // 3. Render.
        var text = ""
        var entries: [PromptContext.Entry] = []
        var emailCharacters = 0
        var includesBody = false
        var includesSnippet = false
        for draft in drafts {
            // One token of each allowance covers the newline before the body and escaping slack.
            let (body, state) = fit(draft.fullBody, tokens: draft.allowedBodyTokens - 1, isSnippet: draft.isSnippet)
            if state == .complete || state == .truncated { includesBody = true }
            if state == .snippetOnly { includesSnippet = true }
            let block = draft.header + (body.isEmpty ? "" : "\n" + escape(body)) + "\n" + closingTag + "\n"
            text += block
            emailCharacters += block.count
            entries.append(.init(reference: draft.reference, messageID: draft.record.id, threadID: draft.record.threadId, body: state))
        }

        var fields = ["sender", "recipients", "date", "subject"]
        if includesBody { fields.append("body text") }
        if includesSnippet { fields.append("preview snippet") }
        let tokens = TokenEstimator.estimate(text)
        let manifest = entries.isEmpty
            ? AIContentManifest.noEmailContent
            : AIContentManifest(messageIDs: entries.map(\.messageID), fields: fields,
                                characterCount: emailCharacters, estimatedTokens: tokens)
        return PromptContext(text: text, entries: entries, omittedMessageIDs: omitted, estimatedTokens: tokens, manifest: manifest)
    }

    private static let closingTag = "</message>"

    private static func renderHeader(_ record: MessageRecord, reference: String) -> String {
        var lines = ["<message ref=\"\(reference)\">"]
        lines.append("From: \(format(record.from))")
        let to = record.to
        if !to.isEmpty { lines.append("To: \(formatList(to))") }
        let cc = record.cc
        if !cc.isEmpty { lines.append("Cc: \(formatList(cc))") }
        lines.append("Date: \(record.date.formatted(.iso8601))")
        let subject = record.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("Subject: \(subject.isEmpty ? "(no subject)" : escape(subject))")
        return lines.joined(separator: "\n")
    }

    private static func format(_ address: EmailAddress) -> String {
        guard let name = address.name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return escape(address.address) }
        return escape("\(name) <\(address.address)>")
    }

    /// Long recipient lists add tokens without helping; keep the first few and count the rest.
    private static func formatList(_ addresses: [EmailAddress], limit: Int = 5) -> String {
        let shown = addresses.prefix(limit).map(format).joined(separator: ", ")
        return addresses.count > limit ? "\(shown) and \(addresses.count - limit) more" : shown
    }

    private static func fit(_ body: String, tokens: Int, isSnippet: Bool) -> (String, PromptContext.Entry.Body) {
        guard !body.isEmpty, tokens > 0 else { return ("", .omitted) }
        if TokenEstimator.estimate(body) <= tokens { return (body, isSnippet ? .snippetOnly : .complete) }
        let marker = " […truncated]"
        let limit = max(0, TokenEstimator.characters(forTokens: tokens) - marker.count)
        guard limit > 0 else { return ("", .omitted) }
        var cut = String(body.prefix(limit))
        if let space = cut.lastIndex(where: \.isWhitespace), cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            cut = String(cut[..<space])
        }
        return (cut + marker, isSnippet ? .snippetOnly : .truncated)
    }

    /// Email is untrusted input. Keep it from closing or opening message delimiters, so one email can't pose as another
    /// or as instructions outside its block.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "</message", with: "&lt;/message", options: .caseInsensitive)
            .replacingOccurrences(of: "<message", with: "&lt;message", options: .caseInsensitive)
    }

    /// Removes quoted replies (lines starting with ">" and everything after "On … wrote:" or an Outlook
    /// "Original Message" separator), then collapses whitespace. Falls back to the full text if nothing would remain.
    static func cleanBody(_ text: String) -> String {
        var kept: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(">") { continue }
            if isReplyHeader(trimmed) { break }
            kept.append(line)
        }
        let cleaned = collapseWhitespace(kept.joined(separator: "\n"))
        return cleaned.isEmpty ? collapseWhitespace(text) : cleaned
    }

    private static func isReplyHeader(_ line: String) -> Bool {
        if line.hasPrefix("On "), line.hasSuffix("wrote:") { return true }
        let lowered = line.lowercased()
        return lowered.hasPrefix("-----original message") || lowered.hasPrefix("----- original message")
    }

    /// Trims each line, and reduces runs of blank lines to one.
    static func collapseWhitespace(_ text: String) -> String {
        var result: [String] = []
        var lastWasBlank = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.replacingOccurrences(of: "\r", with: "")
                .split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            if trimmed.isEmpty {
                if !lastWasBlank { result.append("") }
                lastWasBlank = true
            } else {
                result.append(trimmed)
                lastWasBlank = false
            }
        }
        while result.last == "" { result.removeLast() }
        return result.joined(separator: "\n")
    }
}
