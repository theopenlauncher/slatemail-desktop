import CoreFoundation
import Foundation
import SlateMailDomain

/// Provider-neutral MIME helpers: transfer decodings, charsets, RFC 2047 encoded words, header parameters and address lists.
///
/// Every function is total: malformed input yields a best-effort result (plus an issue where relevant), never a crash.
public enum MIME {
    // MARK: Base64

    /// Decodes base64url (RFC 4648 §5), as Gmail uses for body data. Tolerates missing padding and whitespace.
    public static func base64URLDecode(_ string: String) -> Data? {
        var normalized = String(string.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder == 1 { return nil }  // Never valid base64.
        if remainder > 0 { normalized += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: normalized)
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Charsets

    /// Maps an IANA charset name to a String encoding, or `nil` if unknown.
    public static func encoding(forCharset charset: String) -> String.Encoding? {
        let name = charset.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
        switch name {
        case "utf-8", "utf8": return .utf8
        case "us-ascii", "ascii": return .ascii
        case "iso-8859-1", "latin1": return .isoLatin1
        case "windows-1252", "cp1252": return .windowsCP1252
        default: break
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    /// Decodes text bytes in the declared charset. When the charset is unknown or the bytes don't match it,
    /// falls back to UTF-8, then Windows-1252 (which accepts any byte), and reports why.
    public static func decodeText(_ data: Data, charset: String?) -> (text: String, issue: String?) {
        var issue: String?
        if let charset, !charset.isEmpty {
            if let encoding = encoding(forCharset: charset) {
                if let text = String(data: data, encoding: encoding) { return (text, nil) }
                // Mislabelled 8-bit text declared as US-ASCII is common and harmless; UTF-8 usually fixes it.
                issue = "Text declared as \(charset) contained invalid bytes."
            } else {
                issue = "Unknown character set “\(charset)”."
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            return (text, issue.map { $0 + " Decoded as UTF-8." })
        }
        let fallback = String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        return (fallback, (issue ?? "Text wasn't valid UTF-8.") + " Decoded as Windows-1252; some characters may be wrong.")
    }

    // MARK: Quoted-printable

    public static func quotedPrintableDecode(_ string: String) -> Data {
        var output = Data()
        let bytes = Array(string.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "="), index + 1 < bytes.count {
                // Soft line break.
                if bytes[index + 1] == UInt8(ascii: "\r"), index + 2 < bytes.count, bytes[index + 2] == UInt8(ascii: "\n") {
                    index += 3
                    continue
                }
                if bytes[index + 1] == UInt8(ascii: "\n") {
                    index += 2
                    continue
                }
                if index + 2 < bytes.count, let value = UInt8(String(decoding: bytes[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                    output.append(value)
                    index += 3
                    continue
                }
            }
            output.append(byte)
            index += 1
        }
        return output
    }

    // MARK: RFC 2047 encoded words

    /// Decodes `=?charset?B|Q?text?=` encoded words in a header value. Whitespace between adjacent encoded words is dropped.
    public static func decodeEncodedWords(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        let pattern = /=\?([^?\s]+)\?([bBqQ])\?([^?\s]*)\?=/
        var result = ""
        var remainder = Substring(value)
        var previousWasEncodedWord = false
        while let match = remainder.firstMatch(of: pattern) {
            let between = remainder[remainder.startIndex..<match.range.lowerBound]
            if !(previousWasEncodedWord && between.allSatisfy(\.isWhitespace)) {
                result += between
            }
            let charset = String(match.output.1).split(separator: "*").first.map(String.init) ?? "utf-8"  // RFC 2231 language suffix.
            let payload = String(match.output.3)
            let data: Data?
            if match.output.2.lowercased() == "b" {
                data = Data(base64Encoded: paddedBase64(payload))
            } else {
                data = quotedPrintableDecode(payload.replacingOccurrences(of: "_", with: " "))
            }
            if let data {
                result += decodeText(data, charset: charset).text
            } else {
                result += remainder[match.range]  // Undecodable: keep the original text rather than lose it.
            }
            remainder = remainder[match.range.upperBound...]
            previousWasEncodedWord = true
        }
        result += remainder
        return result
    }

    private static func paddedBase64(_ string: String) -> String {
        let remainder = string.count % 4
        return remainder == 0 ? string : string + String(repeating: "=", count: 4 - remainder)
    }

    // MARK: Header parameters

    /// Splits `type/subtype; name=value; name*=utf-8''encoded` into a lowercased MIME type and parameters
    /// (lowercased names, unquoted and RFC 2231-decoded values).
    public static func parseHeaderParameters(_ value: String) -> (value: String, parameters: [String: String]) {
        let segments = splitOutsideQuotes(value, separator: ";")
        let main = segments.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        var parameters: [String: String] = [:]
        var continuations: [String: [(Int, String, Bool)]] = [:]
        for segment in segments.dropFirst() {
            guard let equals = segment.firstIndex(of: "=") else { continue }
            var name = segment[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var raw = segment[segment.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 {
                raw = String(raw.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            let isExtended = name.hasSuffix("*")
            if isExtended { name.removeLast() }
            // RFC 2231 continuations: name*0, name*1*, …
            if let star = name.lastIndex(of: "*"), let index = Int(name[name.index(after: star)...]) {
                let base = String(name[..<star])
                continuations[base, default: []].append((index, raw, isExtended))
                continue
            }
            parameters[name] = isExtended ? decodeRFC2231(raw) : decodeEncodedWords(raw)
        }
        for (name, parts) in continuations {
            let sorted = parts.sorted { $0.0 < $1.0 }
            let extended = sorted.first?.2 ?? false
            let joined = sorted.map(\.1).joined()
            parameters[name] = extended ? decodeRFC2231(joined) : decodeEncodedWords(joined)
        }
        return (main, parameters)
    }

    /// Decodes `charset'language'percent-encoded`.
    static func decodeRFC2231(_ value: String) -> String {
        let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return value.removingPercentEncoding ?? value }
        let charset = String(parts[0])
        var bytes = Data()
        var scalars = Substring(parts[2]).utf8.makeIterator()
        while let byte = scalars.next() {
            if byte == UInt8(ascii: "%"), let high = scalars.next(), let low = scalars.next(),
               let value = UInt8(String(decoding: [high, low], as: UTF8.self), radix: 16) {
                bytes.append(value)
            } else {
                bytes.append(byte)
            }
        }
        return decodeText(bytes, charset: charset.isEmpty ? "utf-8" : charset).text
    }

    // MARK: Addresses

    /// Parses an RFC 5322 address list: `"Last, First" <a@b.c>, d@e.f, Group: g@h.i;`.
    /// Entries without an address are skipped; display names are decoded and unquoted.
    public static func parseAddressList(_ value: String) -> [EmailAddress] {
        splitOutsideQuotes(value, separator: ",").compactMap { parseAddress(String($0)) }
    }

    public static func parseAddress(_ raw: String) -> EmailAddress? {
        var entry = removeComments(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        // Group syntax: strip "Group name:" and a trailing ";".
        if let colon = indexOutsideQuotes(of: ":", in: entry), !entry[..<colon].contains("<"), !entry[..<colon].contains("@") {
            entry = String(entry[entry.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        if entry.hasSuffix(";") { entry.removeLast() }
        entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.isEmpty else { return nil }

        if let open = entry.lastIndex(of: "<"), let close = entry.lastIndex(of: ">"), open < close {
            let address = entry[entry.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            var name = entry[..<open].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
                name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            name = decodeEncodedWords(name).trimmingCharacters(in: .whitespaces)
            guard !address.isEmpty else { return name.isEmpty ? nil : EmailAddress(name: name, address: "") }
            return EmailAddress(name: name.isEmpty ? nil : name, address: address)
        }
        return EmailAddress(name: nil, address: entry)
    }

    // MARK: Helpers

    static func splitOutsideQuotes(_ value: String, separator: Character) -> [Substring] {
        var parts: [Substring] = []
        var inQuotes = false
        var angleDepth = 0
        var escaped = false
        var start = value.startIndex
        for index in value.indices {
            let character = value[index]
            if escaped { escaped = false; continue }
            switch character {
            case "\\" where inQuotes: escaped = true
            case "\"": inQuotes.toggle()
            case "<" where !inQuotes: angleDepth += 1
            case ">" where !inQuotes: angleDepth = max(0, angleDepth - 1)
            case separator where !inQuotes && angleDepth == 0:
                parts.append(value[start..<index])
                start = value.index(after: index)
            default: break
            }
        }
        parts.append(value[start...])
        return parts
    }

    private static func indexOutsideQuotes(of target: Character, in value: String) -> String.Index? {
        var inQuotes = false
        for index in value.indices {
            if value[index] == "\"" { inQuotes.toggle() }
            if value[index] == target, !inQuotes { return index }
        }
        return nil
    }

    private static func removeComments(_ value: String) -> String {
        guard value.contains("(") else { return value }
        var result = ""
        var depth = 0
        var inQuotes = false
        for character in value {
            if character == "\"", depth == 0 { inQuotes.toggle() }
            if !inQuotes, character == "(" { depth += 1; continue }
            if !inQuotes, character == ")", depth > 0 { depth -= 1; continue }
            if depth == 0 { result.append(character) }
        }
        return result
    }
}

/// Converts HTML email bodies to plain text, for search indexing and for messages without a text part.
public enum HTMLText {
    public static func plainText(fromHTML html: String) -> String {
        var text = html
        // Drop content that is never visible.
        for tag in ["head", "style", "script", "title"] {
            text = text.replacing(try! Regex("(?is)<\(tag)\\b.*?</\(tag)\\s*>"), with: "")  // Literal, known-valid pattern.
        }
        text = text.replacing(/(?s)<!--.*?-->/, with: "")
        text = text.replacing(/(?i)<br\s*\/?>/, with: "\n")
        text = text.replacing(/(?i)<\/(p|div|tr|h[1-6]|li|blockquote|table)\s*>/, with: "\n")
        text = text.replacing(/(?i)<li\b[^>]*>/, with: "• ")
        text = text.replacing(/<[^>]*>/, with: "")
        text = decodeEntities(text)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacing(/[ \t\u{00A0}]+/, with: " ").trimmingCharacters(in: .whitespaces) }
        var collapsed: [String] = []
        for line in lines {
            if line.isEmpty, collapsed.last?.isEmpty ?? true { continue }
            collapsed.append(line)
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "ndash": "–", "mdash": "—",
        "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "copy": "©", "reg": "®", "trade": "™",
        "euro": "€", "pound": "£", "zwnj": "", "zwj": "", "shy": "",
    ]

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing(/&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});/) { match in
            let entity = String(match.output.1)
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                return UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.output.0)
            }
            if entity.hasPrefix("#") {
                return UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.output.0)
            }
            return namedEntities[entity.lowercased()] ?? String(match.output.0)
        }
    }
}
