import Foundation
import SlateMailDomain
import SlateMailEmail

/// Gmail label semantics shared by the parser and the provider.
enum GmailLabels {
    static let unread = "UNREAD"
    static let starred = "STARRED"
    /// Labels that SlateMail stores as message state rather than folders.
    static let stateLabels: Set<String> = [unread, starred]

    static func folderIDs(_ labelIDs: [String]) -> [String] {
        labelIDs.filter { !stateLabels.contains($0) }
    }

    static func role(for id: String) -> FolderRole {
        switch id {
        case "INBOX": .inbox
        case "SENT": .sent
        case "DRAFT": .drafts
        case "TRASH": .trash
        case "SPAM": .spam
        default: .label
        }
    }

    static func displayName(id: String, name: String) -> String {
        switch id {
        case "INBOX": "Inbox"
        case "SENT": "Sent"
        case "DRAFT": "Drafts"
        case "TRASH": "Trash"
        case "SPAM": "Spam"
        case "IMPORTANT": "Important"
        case "CHAT": "Chats"
        case "CATEGORY_PERSONAL": "Primary"
        case "CATEGORY_SOCIAL": "Social"
        case "CATEGORY_PROMOTIONS": "Promotions"
        case "CATEGORY_UPDATES": "Updates"
        case "CATEGORY_FORUMS": "Forums"
        default: name
        }
    }
}

/// Turns a Gmail `format=full` (or `format=metadata`) message into a provider-neutral `RemoteMessage`.
///
/// Gmail delivers each part's body already transfer-decoded (base64/quoted-printable removed) and base64url-encoded,
/// in the part's original charset. The parser walks the MIME tree, decodes text in its declared charset, prefers the
/// first non-attachment `text/plain` and `text/html` parts, and collects attachment metadata. Anything it can't decode
/// is recorded as an issue on the message — never dropped silently and never fatal.
enum GmailMessageParser {
    /// Nesting deeper than this is treated as malformed (protects against pathological messages).
    static let maxDepth = 32

    static func parse(_ message: GmailMessage, detail: MessageDetailLevel) -> RemoteMessage {
        var issues: [String] = []
        let payload = message.payload
        if payload == nil { issues.append("The message had no MIME payload.") }

        let header = { (name: String) in payload?.header(name).map(MIME.decodeEncodedWords) }
        let labels = message.labelIds ?? []

        var from = header("From").flatMap { MIME.parseAddressList($0).first }
        if from == nil {
            if header("From") != nil { issues.append("The sender address couldn't be read.") }
            from = EmailAddress(name: nil, address: "")
        }

        let date: Date
        if let millis = message.internalDate.flatMap(Double.init) {
            date = Date(timeIntervalSince1970: millis / 1000)
        } else if let parsed = header("Date").flatMap(parseRFC5322Date) {
            date = parsed
        } else {
            date = Date(timeIntervalSince1970: 0)
            issues.append("The message date couldn't be read.")
        }

        var body: RemoteMessageBody?
        if detail == .full, let payload {
            var collector = BodyCollector()
            collector.walk(payload, depth: 0)
            var text = collector.text
            let html = collector.html
            if text == nil, let html { text = HTMLText.plainText(fromHTML: html) }
            body = RemoteMessageBody(text: text, html: html, attachments: collector.attachments, issues: collector.issues)
        }

        return RemoteMessage(
            id: message.id,
            threadID: message.threadId ?? message.id,
            folderIDs: GmailLabels.folderIDs(labels),
            isRead: !labels.contains(GmailLabels.unread),
            isFlagged: labels.contains(GmailLabels.starred),
            date: date,
            from: from!,
            to: header("To").map(MIME.parseAddressList) ?? [],
            cc: header("Cc").map(MIME.parseAddressList) ?? [],
            subject: header("Subject") ?? "",
            snippet: HTMLText.decodeEntities(message.snippet ?? ""),
            rfc822MessageID: header("Message-ID") ?? header("Message-Id"),
            cursor: message.historyId,
            body: body,
            issues: issues)
    }

    static func parseRFC5322Date(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let cleaned = value.replacing(/\s*\([^)]*\)\s*$/, with: "").trimmingCharacters(in: .whitespaces)
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z", "EEE, d MMM yy HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: cleaned) { return date }
        }
        return nil
    }

    /// Depth-first walk of the MIME tree.
    struct BodyCollector {
        var text: String?
        var html: String?
        var attachments: [RemoteAttachment] = []
        var issues: [String] = []

        mutating func walk(_ part: GmailMessagePart, depth: Int) {
            guard depth <= GmailMessageParser.maxDepth else {
                issues.append("The message's MIME structure is nested too deeply; deeper parts were skipped.")
                return
            }
            let contentType = MIME.parseHeaderParameters(part.header("Content-Type") ?? part.mimeType ?? "text/plain")
            let mimeType = (part.mimeType?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? contentType.value
            let disposition = part.header("Content-Disposition").map(MIME.parseHeaderParameters)
            let filename = Self.filename(part: part, contentType: contentType.parameters, disposition: disposition?.parameters)

            if mimeType.hasPrefix("multipart/") {
                let children = part.parts ?? []
                if children.isEmpty { issues.append("A multipart section of the message was empty.") }
                for child in children { walk(child, depth: depth + 1) }
                return
            }

            let isAttachment = disposition?.value == "attachment" || filename != nil
                || !(mimeType.hasPrefix("text/") || mimeType == "message/rfc822")
            if isAttachment {
                collectAttachment(part, mimeType: mimeType, filename: filename)
                return
            }

            if mimeType == "message/rfc822" {
                // An inline forwarded message: Gmail exposes its tree as sub-parts.
                for child in part.parts ?? [] { walk(child, depth: depth + 1) }
                return
            }

            guard mimeType == "text/plain" || mimeType == "text/html" else {
                // Other inline text (text/calendar, text/csv…) is offered as an attachment so nothing is lost.
                collectAttachment(part, mimeType: mimeType, filename: nil)
                return
            }
            guard (mimeType == "text/plain" && text == nil) || (mimeType == "text/html" && html == nil) else {
                // Additional inline text parts (rare, e.g. split multipart/mixed bodies) are appended.
                if let decoded = decodeText(part, charset: contentType.parameters["charset"]) {
                    if mimeType == "text/plain" { text = (text ?? "") + "\n\n" + decoded } else { html = (html ?? "") + decoded }
                }
                return
            }
            let decoded = decodeText(part, charset: contentType.parameters["charset"])
            if mimeType == "text/plain" { text = decoded } else { html = decoded }
        }

        private mutating func decodeText(_ part: GmailMessagePart, charset: String?) -> String? {
            guard let data = part.body?.data else {
                if part.body?.attachmentId != nil {
                    // Very large text bodies are served as attachments by Gmail; keep them reachable.
                    collectAttachment(part, mimeType: part.mimeType ?? "text/plain", filename: nil)
                }
                return nil
            }
            guard let bytes = MIME.base64URLDecode(data) else {
                issues.append("A \(part.mimeType ?? "text") part wasn't valid base64 and couldn't be shown.")
                return nil
            }
            let (text, issue) = MIME.decodeText(bytes, charset: charset)
            if let issue { issues.append(issue) }
            return text
        }

        private mutating func collectAttachment(_ part: GmailMessagePart, mimeType: String, filename: String?) {
            let size = part.body?.size ?? 0
            let id: String
            if let attachmentID = part.body?.attachmentId, !attachmentID.isEmpty {
                id = attachmentID
            } else if let partID = part.partId, part.body?.data != nil {
                // Small parts arrive inline; the provider re-reads them from the message by part ID.
                id = GmailProvider.inlinePartPrefix + partID
            } else {
                if size > 0 || filename != nil {
                    issues.append("An attachment (\(filename ?? mimeType)) had no downloadable content.")
                }
                return
            }
            let name = filename ?? "Untitled.\(Self.fileExtension(for: mimeType))"
            attachments.append(RemoteAttachment(id: id, filename: name, mimeType: mimeType, byteCount: size))
        }

        static func filename(part: GmailMessagePart, contentType: [String: String], disposition: [String: String]?) -> String? {
            let candidates = [part.filename, disposition?["filename"], contentType["name"]]
            return candidates.compactMap { $0 }.map { MIME.decodeEncodedWords($0) }.first { !$0.isEmpty }
        }

        static func fileExtension(for mimeType: String) -> String {
            switch mimeType {
            case "text/calendar": "ics"
            case "text/csv": "csv"
            case "message/rfc822": "eml"
            case "application/pdf": "pdf"
            case "image/png": "png"
            case "image/jpeg": "jpg"
            default: mimeType.hasPrefix("text/") ? "txt" : "bin"
            }
        }
    }
}
