import Foundation
import Testing
import SlateMailDomain
@testable import SlateMailEmail

@Suite("MIME helpers")
struct MIMETests {
    @Test func base64URLRoundTripsWithoutPadding() throws {
        let data = Data([0xFB, 0xFF, 0xBF, 0x00, 0x41])
        let encoded = MIME.base64URLEncode(data)
        #expect(!encoded.contains("+") && !encoded.contains("/") && !encoded.contains("="))
        #expect(MIME.base64URLDecode(encoded) == data)
        #expect(MIME.base64URLDecode("SGVsbG8\n") == Data("Hello".utf8))
        #expect(MIME.base64URLDecode("A") == nil)
        #expect(MIME.base64URLDecode("!!!!") == nil)
    }

    @Test func decodesDeclaredCharsets() {
        let latin1 = Data([0x43, 0x61, 0x66, 0xE9])  // "Café" in ISO-8859-1
        #expect(MIME.decodeText(latin1, charset: "ISO-8859-1") == ("Café", nil))
        #expect(MIME.decodeText(latin1, charset: "\"iso-8859-1\"").text == "Café")
        let shiftJIS = "日本".data(using: .shiftJIS)!
        #expect(MIME.decodeText(shiftJIS, charset: "Shift_JIS").text == "日本")
        #expect(MIME.decodeText(Data("Grüße".utf8), charset: nil) == ("Grüße", nil))
    }

    @Test func reportsUnknownCharsetsAndInvalidBytes() {
        let unknown = MIME.decodeText(Data("hello".utf8), charset: "x-made-up")
        #expect(unknown.text == "hello")
        #expect(unknown.issue?.contains("x-made-up") == true)

        let invalid = MIME.decodeText(Data([0x43, 0x61, 0x66, 0xE9]), charset: "utf-8")
        #expect(invalid.text == "Café")  // Falls back to Windows-1252.
        #expect(invalid.issue != nil)
    }

    @Test func decodesQuotedPrintable() {
        #expect(String(decoding: MIME.quotedPrintableDecode("Caf=C3=A9 =\r\nau lait=3D"), as: UTF8.self) == "Café au lait=")
        #expect(String(decoding: MIME.quotedPrintableDecode("broken =ZZ end"), as: UTF8.self) == "broken =ZZ end")
    }

    @Test func decodesEncodedWords() {
        #expect(MIME.decodeEncodedWords("=?UTF-8?B?w4lsw6huZQ==?=") == "Élène")
        #expect(MIME.decodeEncodedWords("=?iso-8859-1?Q?Caf=E9_cr=E8me?= menu") == "Café crème menu")
        // Whitespace between adjacent encoded words is dropped.
        #expect(MIME.decodeEncodedWords("=?UTF-8?Q?Hel?= =?UTF-8?Q?lo?=") == "Hello")
        #expect(MIME.decodeEncodedWords("Re: =?utf-8?q?R=C3=A9sum=C3=A9?= attached") == "Re: Résumé attached")
        #expect(MIME.decodeEncodedWords("plain subject") == "plain subject")
        // Malformed input is left as is, never dropped.
        #expect(MIME.decodeEncodedWords("=?utf-8?B?***?=") == "=?utf-8?B?***?=")
    }

    @Test func parsesHeaderParameters() {
        let simple = MIME.parseHeaderParameters("text/plain; charset=\"ISO-8859-1\"; format=flowed")
        #expect(simple.value == "text/plain")
        #expect(simple.parameters["charset"] == "ISO-8859-1")
        #expect(simple.parameters["format"] == "flowed")

        let extended = MIME.parseHeaderParameters("attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf")
        #expect(extended.value == "attachment")
        #expect(extended.parameters["filename"] == "résumé.pdf")

        let continued = MIME.parseHeaderParameters("attachment; filename*0=\"long-\"; filename*1=\"name.txt\"")
        #expect(continued.parameters["filename"] == "long-name.txt")

        let quotedSemicolon = MIME.parseHeaderParameters("attachment; filename=\"a;b.txt\"")
        #expect(quotedSemicolon.parameters["filename"] == "a;b.txt")
    }

    @Test func parsesAddressLists() {
        let list = MIME.parseAddressList(#""Raman, Priya" <priya@example.com>, marcus@example.com, =?UTF-8?Q?Ren=C3=A9e?= <renee@example.com>"#)
        #expect(list == [
            EmailAddress(name: "Raman, Priya", address: "priya@example.com"),
            EmailAddress(name: nil, address: "marcus@example.com"),
            EmailAddress(name: "Renée", address: "renee@example.com"),
        ])
        #expect(MIME.parseAddressList("Team: a@example.com, b@example.com;").map(\.address) == ["a@example.com", "b@example.com"])
        #expect(MIME.parseAddressList("undisclosed-recipients:;").isEmpty)
        #expect(MIME.parseAddressList("alex@example.com (Alex Smith)") == [EmailAddress(address: "alex@example.com")])
        #expect(MIME.parseAddressList("").isEmpty)
    }

    @Test func convertsHTMLToText() {
        let html = """
        <html><head><title>T</title><style>p { color: red }</style></head>
        <body><p>Hello&nbsp;<b>there</b> &amp; welcome</p><script>alert(1)</script>
        <ul><li>One</li><li>Two</li></ul>Line<br>break &#233;&#x2014;&unknown;</body></html>
        """
        let text = HTMLText.plainText(fromHTML: html)
        #expect(text == "Hello there & welcome\n\n• One\n• Two\nLine\nbreak é—&unknown;")
    }
}

@Suite("Safe HTML document")
struct SafeHTMLDocumentTests {
    @Test func blocksRemoteContentByDefault() {
        let policy = SafeHTMLDocument.contentSecurityPolicy(allowRemoteImages: false)
        #expect(policy.contains("default-src 'none'"))
        #expect(policy.contains("img-src data: cid:"))
        #expect(!policy.contains("https:"))
        #expect(!policy.contains("script-src"))

        let document = SafeHTMLDocument.make(html: "<img src=\"https://tracker.example/p.gif\">", allowRemoteImages: false)
        // The policy must come before any email content.
        let policyRange = document.range(of: "Content-Security-Policy")!
        let contentRange = document.range(of: "tracker.example")!
        #expect(policyRange.lowerBound < contentRange.lowerBound)
    }

    @Test func allowsRemoteImagesOnlyWhenAsked() {
        let policy = SafeHTMLDocument.contentSecurityPolicy(allowRemoteImages: true)
        #expect(policy.contains("img-src data: cid: https: http:"))
        #expect(policy.contains("default-src 'none'"))
        #expect(policy.contains("frame-src 'none'"))
    }

    @Test func detectsRemoteContent() {
        #expect(SafeHTMLDocument.referencesRemoteContent("<img src='https://a.example/x.png'>"))
        #expect(SafeHTMLDocument.referencesRemoteContent("<td background=\"http://a.example/bg.png\">"))
        #expect(SafeHTMLDocument.referencesRemoteContent("<div style=\"background:url(https://a.example/bg.png)\">"))
        #expect(SafeHTMLDocument.referencesRemoteContent("<link rel=stylesheet href=\"//cdn.example/s.css\">"))
        #expect(!SafeHTMLDocument.referencesRemoteContent("<a href=\"https://example.com\">link</a>"))
        #expect(!SafeHTMLDocument.referencesRemoteContent("<img src=\"data:image/png;base64,AAAA\">"))
    }
}

@Suite("Retry policy")
struct RetryPolicyTests {
    actor RecordingSleeper: Sleeper {
        var delays: [TimeInterval] = []
        func sleep(seconds: TimeInterval) async throws { delays.append(seconds) }
    }

    @Test func delaysGrowExponentiallyWithinJitterBounds() {
        let low = RetryPolicy(baseDelay: 1, maxDelay: 32, random: { 0 })
        let high = RetryPolicy(baseDelay: 1, maxDelay: 32, random: { 1 })
        #expect((1...4).map { low.delay(afterAttempt: $0) } == [0.5, 1, 2, 4])
        #expect((1...4).map { high.delay(afterAttempt: $0) } == [1, 2, 4, 8])
        #expect(high.delay(afterAttempt: 10) == 32)  // Capped.
        #expect(low.delay(afterAttempt: 10) == 16)
    }

    @Test func honoursServerDelayWithinCap() {
        let policy = RetryPolicy(baseDelay: 1, maxDelay: 32, maxServerDelay: 60, random: { 0 })
        #expect(policy.delay(afterAttempt: 1, serverDelay: 10) == 10)
        #expect(policy.delay(afterAttempt: 1, serverDelay: 600) == 60)
        #expect(policy.delay(afterAttempt: 3, serverDelay: 0) == 2)
    }

    @Test func retriesUntilSuccess() async throws {
        let sleeper = RecordingSleeper()
        let policy = RetryPolicy(maxAttempts: 5, baseDelay: 1, random: { 1 })
        let value = try await policy.execute(sleeper: sleeper) { (attempt: Int) async throws(MailProviderError) -> RetryOutcome<Int> in
            attempt < 3 ? .retry(after: nil, error: .unavailable(status: 503)) : .success(attempt)
        }
        #expect(value == 3)
        #expect(await sleeper.delays == [1, 2])
    }

    @Test func givesUpAfterMaxAttemptsWithLastError() async {
        let sleeper = RecordingSleeper()
        let policy = RetryPolicy(maxAttempts: 3, random: { 0 })
        await #expect(throws: MailProviderError.unavailable(status: 429)) {
            _ = try await policy.execute(sleeper: sleeper) { (_: Int) async throws(MailProviderError) -> RetryOutcome<Int> in
                .retry(after: nil, error: .unavailable(status: 429))
            }
        }
        #expect(await sleeper.delays.count == 2)
    }
}
