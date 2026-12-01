import Foundation
@testable import SlateMailEmail
@testable import SlateMailGmail

/// Builders for realistic Gmail API payloads (shapes copied from real `format=full` responses, content invented).
enum GmailFixture {
    static func b64(_ text: String, encoding: String.Encoding = .utf8) -> String {
        MIME.base64URLEncode(text.data(using: encoding)!)
    }

    static func json(_ object: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    static func headers(_ pairs: [(String, String)]) -> [[String: String]] {
        pairs.map { ["name": $0.0, "value": $0.1] }
    }

    static func part(_ id: String, _ mimeType: String, headers extra: [(String, String)] = [], filename: String = "",
                     data: String? = nil, attachmentID: String? = nil, size: Int = 0, parts: [[String: Any]]? = nil) -> [String: Any] {
        var body: [String: Any] = ["size": size]
        if let data { body["data"] = data }
        if let attachmentID { body["attachmentId"] = attachmentID }
        var part: [String: Any] = ["partId": id, "mimeType": mimeType, "filename": filename,
                                   "headers": headers(extra), "body": body]
        if let parts { part["parts"] = parts }
        return part
    }

    static func message(id: String = "18c1f2a3b4c5d6e7", labels: [String] = ["INBOX", "UNREAD", "IMPORTANT"],
                        headers top: [(String, String)], payloadType: String, parts: [[String: Any]]? = nil,
                        bodyData: String? = nil, internalDate: String? = "1764583200000") -> [String: Any] {
        var payload: [String: Any] = ["partId": "", "mimeType": payloadType, "filename": "",
                                      "headers": headers(top), "body": ["size": 0]]
        if let parts { payload["parts"] = parts }
        if let bodyData { payload["body"] = ["size": bodyData.count, "data": bodyData] }
        var message: [String: Any] = [
            "id": id, "threadId": "18c1f2a3b4c50000", "labelIds": labels,
            "snippet": "Hi, legal has finished their review &amp; the terms are attached.",
            "historyId": "4412093", "sizeEstimate": 48213, "payload": payload,
        ]
        if let internalDate { message["internalDate"] = internalDate }
        return message
    }

    static let standardHeaders: [(String, String)] = [
        ("Delivered-To", "me@example.com"),
        ("From", "\"Raman, Priya\" <priya@northwind.example>"),
        ("To", "Me <me@example.com>, team@northwind.example"),
        ("Cc", "=?UTF-8?Q?Ren=C3=A9e_Dubois?= <renee@northwind.example>"),
        ("Subject", "=?UTF-8?B?UTMgdmVuZG9yIGNvbnRyYWN0IOKAkyBzaWduLW9mZg==?="),
        ("Date", "Mon, 1 Dec 2025 10:00:00 +0000"),
        ("Message-ID", "<CAF=abc123@mail.northwind.example>"),
    ]

    /// multipart/mixed { multipart/alternative { text/plain (ISO-8859-1), text/html }, application/pdf }
    static func contractMessage() -> [String: Any] {
        message(headers: standardHeaders + [("Content-Type", "multipart/mixed; boundary=\"000000000000a1b2c3\"")],
                payloadType: "multipart/mixed", parts: [
                    part("0", "multipart/alternative", headers: [("Content-Type", "multipart/alternative; boundary=\"x\"")], parts: [
                        part("0.0", "text/plain", headers: [("Content-Type", "text/plain; charset=\"ISO-8859-1\""),
                                                             ("Content-Transfer-Encoding", "quoted-printable")],
                             data: b64("Hi,\r\n\r\nThe café terms are attached.\r\n\r\nPriya", encoding: .isoLatin1), size: 44),
                        part("0.1", "text/html", headers: [("Content-Type", "text/html; charset=\"UTF-8\"")],
                             data: b64("<div dir=\"ltr\">Hi,<br><br>The café terms are <b>attached</b>.<img src=\"https://t.example/o.gif\"></div>"), size: 96),
                    ]),
                    part("1", "application/pdf", headers: [("Content-Type", "application/pdf; name=\"Contract v3.pdf\""),
                                                           ("Content-Disposition", "attachment; filename=\"Contract v3.pdf\""),
                                                           ("Content-Transfer-Encoding", "base64")],
                         filename: "Contract v3.pdf", attachmentID: "ANGjdJ8_attachment_token", size: 182_311),
                ])
    }
}

actor FakeTokens: AccessTokenProviding {
    private(set) var forcedRefreshes = 0
    private var token = "token-1"

    func accessToken(forceRefresh: Bool) async throws(MailProviderError) -> String {
        if forceRefresh {
            forcedRefreshes += 1
            token = "token-\(forcedRefreshes + 1)"
        }
        return token
    }
}

actor RecordingSleeper: Sleeper {
    private(set) var delays: [TimeInterval] = []
    func sleep(seconds: TimeInterval) async throws { delays.append(seconds) }
}
