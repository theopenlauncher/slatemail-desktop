import Foundation
import Testing
import SlateMailDomain
@testable import SlateMailEmail
@testable import SlateMailGmail

private func decode(_ object: [String: Any]) throws -> GmailMessage {
    try JSONDecoder().decode(GmailMessage.self, from: Data(GmailFixture.json(object).utf8))
}

@Suite("Gmail MIME parsing")
struct GmailParserTests {
    @Test func parsesMultipartMessageWithCharsetAndAttachment() throws {
        let message = GmailMessageParser.parse(try decode(GmailFixture.contractMessage()), detail: .full)

        #expect(message.subject == "Q3 vendor contract – sign-off")
        #expect(message.from == EmailAddress(name: "Raman, Priya", address: "priya@northwind.example"))
        #expect(message.to.map(\.address) == ["me@example.com", "team@northwind.example"])
        #expect(message.cc == [EmailAddress(name: "Renée Dubois", address: "renee@northwind.example")])
        #expect(message.rfc822MessageID == "<CAF=abc123@mail.northwind.example>")
        #expect(message.date == Date(timeIntervalSince1970: 1_764_583_200))
        #expect(message.snippet == "Hi, legal has finished their review & the terms are attached.")
        #expect(message.isRead == false)
        #expect(message.isFlagged == false)
        #expect(message.folderIDs == ["INBOX", "IMPORTANT"])  // UNREAD becomes state, not a folder.
        #expect(message.cursor == "4412093")

        let body = try #require(message.body)
        #expect(body.text == "Hi,\r\n\r\nThe café terms are attached.\r\n\r\nPriya")
        #expect(body.html?.contains("The café terms are <b>attached</b>") == true)
        #expect(body.attachments == [RemoteAttachment(id: "ANGjdJ8_attachment_token", filename: "Contract v3.pdf",
                                                      mimeType: "application/pdf", byteCount: 182_311)])
        #expect(body.issues.isEmpty)
        #expect(message.issues.isEmpty)
    }

    @Test func derivesTextFromHTMLOnlyMessages() throws {
        let raw = GmailFixture.message(
            labels: ["INBOX", "STARRED", "CATEGORY_PROMOTIONS"],
            headers: [("From", "Deals <deals@shop.example>"), ("Subject", "Sale"), ("Content-Type", "text/html; charset=utf-8")],
            payloadType: "text/html",
            bodyData: GmailFixture.b64("<html><body><h1>Big sale</h1><p>Save 20%&nbsp;today</p></body></html>"))
        let message = GmailMessageParser.parse(try decode(raw), detail: .full)
        #expect(message.isRead)
        #expect(message.isFlagged)
        #expect(message.folderIDs == ["INBOX", "CATEGORY_PROMOTIONS"])
        #expect(message.body?.text == "Big sale\nSave 20% today")
        #expect(message.body?.html != nil)
    }

    @Test func recordsMalformedPartsInsteadOfDroppingThem() throws {
        let raw = GmailFixture.message(
            headers: [("From", "x@example.com"), ("Subject", "Broken")],
            payloadType: "multipart/alternative", parts: [
                GmailFixture.part("0", "text/plain", headers: [("Content-Type", "text/plain; charset=utf-8")], data: "A"),
                GmailFixture.part("1", "text/html", headers: [("Content-Type", "text/html; charset=x-klingon")],
                                  data: GmailFixture.b64("<p>ok</p>")),
            ])
        let message = GmailMessageParser.parse(try decode(raw), detail: .full)
        let body = try #require(message.body)
        #expect(body.text == "ok")  // Fell back to the HTML part.
        #expect(body.issues.count == 2)
        #expect(body.issues.contains { $0.contains("base64") })
        #expect(body.issues.contains { $0.contains("x-klingon") })
    }

    @Test func survivesMissingPayloadAndDate() throws {
        let raw: [String: Any] = ["id": "abc", "threadId": "abc", "labelIds": ["INBOX"], "snippet": "", "historyId": "1"]
        let message = GmailMessageParser.parse(try decode(raw), detail: .full)
        #expect(message.id == "abc")
        #expect(message.body == nil)
        #expect(message.issues.contains { $0.contains("no MIME payload") })
        #expect(message.issues.contains { $0.contains("date") })
    }

    @Test func fallsBackToDateHeader() throws {
        let raw = GmailFixture.message(headers: [("From", "a@b.example"), ("Date", "Tue, 2 Dec 2025 09:30:00 +0100 (CET)")],
                                       payloadType: "text/plain", bodyData: GmailFixture.b64("hi"), internalDate: nil)
        let message = GmailMessageParser.parse(try decode(raw), detail: .full)
        #expect(message.date == Date(timeIntervalSince1970: 1_764_664_200))
        #expect(message.issues.isEmpty)
    }

    @Test func keepsInlineAttachmentsAndOtherTextPartsReachable() throws {
        let raw = GmailFixture.message(
            headers: [("From", "cal@example.com")], payloadType: "multipart/mixed", parts: [
                GmailFixture.part("0", "text/plain", headers: [("Content-Type", "text/plain")], data: GmailFixture.b64("See invite")),
                GmailFixture.part("1", "text/calendar", headers: [("Content-Type", "text/calendar; method=REQUEST")],
                                  data: GmailFixture.b64("BEGIN:VCALENDAR"), size: 15),
                GmailFixture.part("2", "image/png", headers: [("Content-Type", "image/png"),
                                                             ("Content-Disposition", "inline; filename*=UTF-8''r%C3%A9sum%C3%A9.png")],
                                  attachmentID: "img-token", size: 2048),
            ])
        let body = try #require(GmailMessageParser.parse(try decode(raw), detail: .full).body)
        #expect(body.text == "See invite")
        #expect(body.attachments.map(\.filename) == ["Untitled.ics", "résumé.png"])
        #expect(body.attachments.first?.id == "part:1")
    }

    @Test func stopsAtPathologicalNesting() throws {
        var part = GmailFixture.part("leaf", "text/plain", data: GmailFixture.b64("deep"))
        for level in 0..<40 { part = GmailFixture.part("n\(level)", "multipart/mixed", parts: [part]) }
        let raw = GmailFixture.message(headers: [("From", "a@b.example")], payloadType: "multipart/mixed", parts: [part])
        let body = try #require(GmailMessageParser.parse(try decode(raw), detail: .full).body)
        #expect(body.text == nil)
        #expect(body.issues.contains { $0.contains("nested too deeply") })
    }

    @Test func metadataFetchHasNoBody() throws {
        let message = GmailMessageParser.parse(try decode(GmailFixture.contractMessage()), detail: .metadata)
        #expect(message.body == nil)
        #expect(message.subject == "Q3 vendor contract – sign-off")
    }

    @Test func translatesHistoryRecords() throws {
        let json = """
        {"historyId": "500", "history": [
          {"id": "401", "messagesAdded": [{"message": {"id": "m1", "threadId": "t1", "labelIds": ["INBOX", "UNREAD"]}}]},
          {"id": "402", "labelsRemoved": [{"message": {"id": "m2", "threadId": "t2"}, "labelIds": ["UNREAD", "INBOX"]}]},
          {"id": "403", "labelsAdded": [{"message": {"id": "m3", "threadId": "t3"}, "labelIds": ["STARRED"]}]},
          {"id": "404", "messagesDeleted": [{"message": {"id": "m4", "threadId": "t4"}}]}
        ]}
        """
        let list = try JSONDecoder().decode(GmailHistoryList.self, from: Data(json.utf8))
        #expect(GmailProvider.changes(from: list.history ?? []) == [
            .added(messageID: "m1"),
            .stateChanged(messageID: "m2", addedFolderIDs: [], removedFolderIDs: ["INBOX"], isRead: true, isFlagged: nil),
            .stateChanged(messageID: "m3", addedFolderIDs: [], removedFolderIDs: [], isRead: nil, isFlagged: true),
            .deleted(messageID: "m4"),
        ])
    }
}
