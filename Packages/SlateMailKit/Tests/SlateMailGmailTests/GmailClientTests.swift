import Foundation
import Testing
import SlateMailDomain
@testable import SlateMailEmail
@testable import SlateMailGmail

private func provider(_ handler: @escaping StubURLProtocol.Handler) -> (GmailProvider, FakeTokens, RecordingSleeper, String) {
    let (session, id) = StubURLProtocol.session(handler)
    let tokens = FakeTokens()
    let sleeper = RecordingSleeper()
    let provider = GmailProvider(tokens: tokens, session: session, retryPolicy: RetryPolicy(maxAttempts: 4, random: { 0 }),
                                 sleeper: sleeper)
    return (provider, tokens, sleeper, id)
}

/// Thread-safe counter for handlers.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Suite("Gmail API client")
struct GmailClientTests {
    @Test func sendsBearerTokenAndDecodesProfile() async throws {
        let (gmail, _, _, id) = provider { _ in .ok(#"{"emailAddress": "me@example.com", "messagesTotal": 10, "threadsTotal": 5, "historyId": "4412093"}"#) }
        let profile = try await gmail.profile()
        #expect(profile == RemoteProfile(emailAddress: "me@example.com", cursor: "4412093"))
        let request = try #require(StubURLProtocol.requests(id).first)
        #expect(request.url.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/profile")
        #expect(request.headers["Authorization"] == "Bearer token-1")
    }

    @Test func refreshesOnceOn401ThenSucceeds() async throws {
        let counter = Counter()
        let (gmail, tokens, _, id) = provider { request in
            counter.next() == 1 ? .http(status: 401, json: #"{"error": {"code": 401, "message": "Invalid Credentials"}}"#)
                : .ok(#"{"emailAddress": "me@example.com", "historyId": "1"}"#)
        }
        _ = try await gmail.profile()
        #expect(await tokens.forcedRefreshes == 1)
        #expect(StubURLProtocol.requests(id).map { $0.headers["Authorization"] } == ["Bearer token-1", "Bearer token-2"])
    }

    @Test func asksToReauthenticateAfterSecond401() async throws {
        let (gmail, tokens, _, id) = provider { _ in .http(status: 401, json: "{}") }
        await #expect(throws: MailProviderError.reauthenticationRequired("Gmail rejected SlateMail's sign-in. Connect your account again.")) {
            _ = try await gmail.profile()
        }
        #expect(await tokens.forcedRefreshes == 1)
        #expect(StubURLProtocol.requests(id).count == 2)
    }

    @Test func backsOffOn429HonouringRetryAfter() async throws {
        let counter = Counter()
        let (gmail, _, sleeper, _) = provider { _ in
            counter.next() == 1 ? .http(status: 429, json: "{}", headers: ["Retry-After": "7"])
                : .ok(#"{"labels": [{"id": "INBOX", "name": "INBOX", "type": "system"}, {"id": "UNREAD", "name": "UNREAD"}, {"id": "Label_7", "name": "Receipts", "type": "user"}]}"#)
        }
        let folders = try await gmail.listFolders()
        #expect(folders == [RemoteFolder(id: "INBOX", name: "Inbox", role: .inbox),
                            RemoteFolder(id: "Label_7", name: "Receipts", role: .label)])
        #expect(await sleeper.delays == [7])
    }

    @Test func retriesRateLimit403AndServerErrorsWithGrowingDelays() async throws {
        let counter = Counter()
        let (gmail, _, sleeper, _) = provider { _ in
            switch counter.next() {
            case 1: .http(status: 403, json: #"{"error": {"code": 403, "message": "Rate", "errors": [{"reason": "userRateLimitExceeded"}]}}"#)
            case 2: .http(status: 503, json: "{}")
            default: .ok(#"{"emailAddress": "me@example.com", "historyId": "1"}"#)
            }
        }
        _ = try await gmail.profile()
        #expect(await sleeper.delays == [0.5, 1])  // random = 0 → lower jitter bound.
    }

    @Test func givesUpWhenServiceStaysUnavailable() async throws {
        let (gmail, _, sleeper, id) = provider { _ in .http(status: 503, json: "{}") }
        await #expect(throws: MailProviderError.unavailable(status: 503)) { _ = try await gmail.profile() }
        #expect(StubURLProtocol.requests(id).count == 4)
        #expect(await sleeper.delays.count == 3)
    }

    @Test func reportsMissingPermissionWithoutRetrying() async throws {
        let (gmail, _, _, id) = provider { _ in
            .http(status: 403, json: #"{"error": {"code": 403, "message": "Request had insufficient authentication scopes.", "status": "PERMISSION_DENIED", "errors": [{"reason": "insufficientPermissions"}]}}"#)
        }
        await #expect {
            _ = try await gmail.profile()
        } throws: { error in
            if case MailProviderError.forbidden = error { return true }
            return false
        }
        #expect(StubURLProtocol.requests(id).count == 1)
    }

    @Test func offlineFailsFastAndTimeoutsRetry() async throws {
        let (offline, _, _, offlineID) = provider { _ in .failure(.notConnectedToInternet) }
        await #expect(throws: MailProviderError.offline) { _ = try await offline.profile() }
        #expect(StubURLProtocol.requests(offlineID).count == 1)

        let counter = Counter()
        let (flaky, _, _, flakyID) = provider { _ in
            counter.next() == 1 ? .failure(.networkConnectionLost) : .ok(#"{"emailAddress": "me@example.com", "historyId": "1"}"#)
        }
        _ = try await flaky.profile()
        #expect(StubURLProtocol.requests(flakyID).count == 2)
    }

    @Test func expiredHistoryMapsToCursorExpired() async throws {
        let (gmail, _, _, id) = provider { _ in .http(status: 404, json: #"{"error": {"code": 404, "message": "Requested entity was not found."}}"#) }
        await #expect(throws: MailProviderError.cursorExpired) { _ = try await gmail.changes(since: "123", pageToken: nil) }
        let request = try #require(StubURLProtocol.requests(id).first)
        #expect(request.query("startHistoryId") == ["123"])
        #expect(request.query("historyTypes") == ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"])
    }

    @Test func buildsListQueries() async throws {
        let (gmail, _, _, id) = provider { _ in .ok(#"{"messages": [{"id": "a", "threadId": "t"}], "nextPageToken": "n2", "resultSizeEstimate": 1}"#) }
        let after = Date(timeIntervalSince1970: 1_700_000_000)
        let page = try await gmail.listMessageIDs(MessageListQuery(receivedAfter: after, pageSize: 100), pageToken: "n1")
        #expect(page == MessageIDPage(ids: ["a"], nextPageToken: "n2"))
        _ = try await gmail.listMessageIDs(MessageListQuery(receivedBefore: after, folderIDs: ["INBOX"], pageSize: 50), pageToken: nil)
        _ = try await gmail.listMessageIDs(MessageListQuery(folderIDs: ["CATEGORY_PROMOTIONS", "CATEGORY_UPDATES"]), pageToken: nil)

        let requests = StubURLProtocol.requests(id)
        #expect(requests[0].query("q") == ["after:1700000000"])
        #expect(requests[0].query("pageToken") == ["n1"])
        #expect(requests[0].query("maxResults") == ["100"])
        #expect(requests[1].query("labelIds") == ["INBOX"])
        #expect(requests[1].query("q") == ["before:1700000000"])
        #expect(requests[2].query("q") == ["{category:promotions category:updates}"])
        await #expect(throws: MailProviderError.self) {
            _ = try await gmail.listMessageIDs(MessageListQuery(folderIDs: ["Label_1", "Label_2"]), pageToken: nil)
        }
    }

    @Test func fetchesFullMessagesAndAttachments() async throws {
        let message = GmailFixture.json(GmailFixture.contractMessage())
        let (gmail, _, _, id) = provider { request in
            if request.path.hasSuffix("/attachments/ANGjdJ8_attachment_token") {
                return .ok(GmailFixture.json(["size": 9, "data": GmailFixture.b64("%PDF-1.7\n")]))
            }
            return .ok(message)
        }
        let fetched = try await gmail.fetchMessage(id: "18c1f2a3b4c5d6e7", detail: .full)
        #expect(fetched.body?.attachments.count == 1)
        let data = try await gmail.fetchAttachment(messageID: "18c1f2a3b4c5d6e7", attachmentID: "ANGjdJ8_attachment_token")
        #expect(data == Data("%PDF-1.7\n".utf8))

        _ = try await gmail.fetchMessage(id: "x", detail: .metadata)
        let metadataRequest = StubURLProtocol.requests(id)[2]
        #expect(metadataRequest.query("format") == ["metadata"])
        #expect(metadataRequest.query("metadataHeaders") == GmailProvider.metadataHeaders)
    }

    @Test func fetchesInlinePartAttachmentsFromTheMessage() async throws {
        let raw = GmailFixture.message(headers: [("From", "a@b.example")], payloadType: "multipart/mixed", parts: [
            GmailFixture.part("0", "text/plain", data: GmailFixture.b64("hi")),
            GmailFixture.part("1", "text/calendar", data: GmailFixture.b64("BEGIN:VCALENDAR"), size: 15),
        ])
        let json = GmailFixture.json(raw)
        let (gmail, _, _, _) = provider { _ in .ok(json) }
        let data = try await gmail.fetchAttachment(messageID: "m", attachmentID: "part:1")
        #expect(data == Data("BEGIN:VCALENDAR".utf8))
    }

    @Test func notFoundMessageIsReported() async throws {
        let (gmail, _, _, _) = provider { _ in .http(status: 404, json: "{}") }
        await #expect(throws: MailProviderError.notFound) { _ = try await gmail.fetchMessage(id: "gone", detail: .full) }
    }
}
