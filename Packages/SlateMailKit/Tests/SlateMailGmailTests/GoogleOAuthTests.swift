import Foundation
import Testing
import SlateMailSecurity
@testable import SlateMailEmail
@testable import SlateMailGmail

private let clientID = "1234567890-abcdefghij.apps.googleusercontent.com"

private func oauth(_ handler: @escaping StubURLProtocol.Handler) throws -> (GoogleOAuthClient, String, URLSession) {
    let (session, id) = StubURLProtocol.session(handler)
    return (GoogleOAuthClient(configuration: try GoogleOAuthConfiguration(clientID: clientID), session: session), id, session)
}

private let tokenJSON = #"{"access_token": "ya29.access", "expires_in": 3599, "refresh_token": "1//refresh", "scope": "https://www.googleapis.com/auth/gmail.readonly", "token_type": "Bearer"}"#

@Suite("Google OAuth")
struct GoogleOAuthTests {
    @Test func validatesClientIDAndDerivesRedirect() throws {
        let configuration = try GoogleOAuthConfiguration(clientID: "  \(clientID)\n")
        #expect(configuration.reversedClientID == "com.googleusercontent.apps.1234567890-abcdefghij")
        #expect(configuration.redirectURI == "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect")
        #expect(configuration.callbackScheme == configuration.reversedClientID)
        #expect(configuration.scopes == ["https://www.googleapis.com/auth/gmail.readonly"])

        #expect(throws: GoogleAuthError.notConfigured) { try GoogleOAuthConfiguration(clientID: nil) }
        #expect(throws: GoogleAuthError.notConfigured) { try GoogleOAuthConfiguration(clientID: "") }
        #expect(throws: GoogleAuthError.notConfigured) { try GoogleOAuthConfiguration(clientID: "$(GOOGLE_OAUTH_CLIENT_ID)") }
        #expect(throws: GoogleAuthError.invalidClientID) { try GoogleOAuthConfiguration(clientID: "not-a-client-id") }
        #expect(throws: GoogleAuthError.invalidClientID) { try GoogleOAuthConfiguration(clientID: "a/b.apps.googleusercontent.com") }
    }

    @Test func pkceUsesS256() throws {
        // Challenge computed independently with Python's hashlib/base64.
        #expect(PKCE(verifier: "dBjftJeZ4CVP-mJ92IFqPOQqTNtpLzwB8FrXCyb3GuS").challenge == "7HLJ5sAF8EjG7P0enDStmEeT7gzzoy3nxIy90deo6I0")
        let generated = try PKCE.generate()
        #expect(generated.verifier.count == 43)
        #expect(generated.verifier.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(try PKCE.generate().verifier != generated.verifier)
    }

    @Test func buildsAuthorizationRequest() throws {
        let (client, _, _) = try oauth { _ in .ok("{}") }
        let request = try client.makeAuthorizationRequest(loginHint: "me@example.com")
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        #expect(request.url.host == "accounts.google.com")
        #expect(items["client_id"] == clientID)
        #expect(items["redirect_uri"] == "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect")
        #expect(items["response_type"] == "code")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"] == request.pkce.challenge)
        #expect(items["state"] == request.state)
        #expect(items["scope"] == "https://www.googleapis.com/auth/gmail.readonly")
        #expect(items["login_hint"] == "me@example.com")
        #expect(items["client_secret"] == nil)
    }

    @Test func parsesCallback() throws {
        let (client, _, _) = try oauth { _ in .ok("{}") }
        let base = "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect"
        #expect(try client.authorizationCode(from: URL(string: "\(base)?state=s1&code=4/0Ab&scope=x")!, expectedState: "s1") == "4/0Ab")
        #expect(throws: GoogleAuthError.stateMismatch) {
            try client.authorizationCode(from: URL(string: "\(base)?state=evil&code=4/0Ab")!, expectedState: "s1")
        }
        #expect(throws: GoogleAuthError.accessDenied) {
            try client.authorizationCode(from: URL(string: "\(base)?state=s1&error=access_denied")!, expectedState: "s1")
        }
        #expect(throws: GoogleAuthError.missingAuthorizationCode) {
            try client.authorizationCode(from: URL(string: "\(base)?state=s1")!, expectedState: "s1")
        }
    }

    @Test func exchangesCodeWithVerifierAndNoSecret() async throws {
        let (client, id, _) = try oauth { _ in .ok(tokenJSON) }
        let pkce = PKCE(verifier: "verifier-123")
        let response = try await client.exchange(code: "4/0Ab", pkce: pkce)
        #expect(response.accessToken == "ya29.access")
        #expect(response.refreshToken == "1//refresh")
        #expect(response.grantedScopes == ["https://www.googleapis.com/auth/gmail.readonly"])

        let request = try #require(StubURLProtocol.requests(id).first)
        #expect(request.url == GoogleOAuthConfiguration.tokenEndpoint)
        #expect(request.method == "POST")
        #expect(request.form == [
            "code": "4/0Ab", "client_id": clientID, "grant_type": "authorization_code", "code_verifier": "verifier-123",
            "redirect_uri": "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect",
        ])
    }

    @Test func mapsTokenEndpointErrors() async throws {
        let (revoked, _, _) = try oauth { _ in .http(status: 400, json: #"{"error": "invalid_grant", "error_description": "Token has been expired or revoked."}"#) }
        await #expect(throws: GoogleAuthError.invalidGrant) { _ = try await revoked.refresh(refreshToken: "r") }

        let (broken, _, _) = try oauth { _ in .http(status: 500, json: "oops") }
        await #expect(throws: GoogleAuthError.tokenEndpoint(status: 500, code: "unknown_error")) { _ = try await broken.refresh(refreshToken: "r") }

        let (offline, _, _) = try oauth { _ in .failure(.notConnectedToInternet) }
        await #expect(throws: GoogleAuthError.offline) { _ = try await offline.refresh(refreshToken: "r") }
    }

    @Test func mapsClientConfigurationErrors() async throws {
        let (client, _, _) = try oauth { _ in .ok("{}") }
        let base = "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect"
        for code in ["invalid_request", "invalid_client", "unauthorized_client"] {
            #expect(throws: GoogleAuthError.clientMisconfigured(code)) {
                try client.authorizationCode(from: URL(string: "\(base)?state=s1&error=\(code)")!, expectedState: "s1")
            }
        }
        #expect(throws: GoogleAuthError.authorizationFailed("server_error")) {
            try client.authorizationCode(from: URL(string: "\(base)?state=s1&error=server_error")!, expectedState: "s1")
        }

        let (rejected, _, _) = try oauth { _ in .http(status: 401, json: #"{"error": "invalid_client", "error_description": "Unauthorized"}"#) }
        await #expect(throws: GoogleAuthError.clientMisconfigured("invalid_client")) {
            _ = try await rejected.exchange(code: "4/0Ab", pkce: PKCE(verifier: "v"))
        }

        let message = try #require(GoogleAuthError.clientMisconfigured("invalid_client").errorDescription)
        #expect(message.contains("invalid_client"))
        #expect(message.contains("application type iOS"))
        #expect(message.contains("bundle ID"))
    }

    @Test func revokesAndToleratesAlreadyInvalidTokens() async throws {
        let (client, id, _) = try oauth { _ in .ok("{}") }
        try await client.revoke(token: "1//refresh")
        #expect(StubURLProtocol.requests(id).first?.form == ["token": "1//refresh"])

        let (stale, _, _) = try oauth { _ in .http(status: 400, json: #"{"error": "invalid_token"}"#) }
        try await stale.revoke(token: "gone")
    }
}

@Suite("Google token refresh")
struct GoogleTokenProviderTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ date: Date) { value = date }
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    private func credential(issuedAt: Date) -> GoogleCredential {
        GoogleCredential(emailAddress: "me@example.com", refreshToken: "1//refresh", scopes: [GoogleOAuthConfiguration.gmailReadOnlyScope], issuedAt: issuedAt)
    }

    @Test func cachesUntilNearExpiryThenRefreshesOnce() async throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let counter = Counter()
        let (client, id, _) = try oauth { _ in .ok(#"{"access_token": "access-\#(counter.next())", "expires_in": 3600}"#) }
        let tokens = GoogleTokenProvider(credential: credential(issuedAt: clock.now), oauth: client, now: { clock.now })

        // Concurrent first calls share one refresh.
        async let a = tokens.accessToken(forceRefresh: false)
        async let b = tokens.accessToken(forceRefresh: false)
        let (first, second) = try await (a, b)
        #expect(first == "access-1" && second == "access-1")
        #expect(StubURLProtocol.requests(id).count == 1)
        #expect(StubURLProtocol.requests(id).first?.form["grant_type"] == "refresh_token")

        clock.advance(3000)
        #expect(try await tokens.accessToken(forceRefresh: false) == "access-1")
        clock.advance(560)  // Within 60 s of expiry.
        #expect(try await tokens.accessToken(forceRefresh: false) == "access-2")
        #expect(try await tokens.accessToken(forceRefresh: true) == "access-3")
    }

    @Test func explainsTestingModeExpiry() async throws {
        let issued = Date(timeIntervalSince1970: 1_000_000)
        let (client, _, _) = try oauth { _ in .http(status: 400, json: #"{"error": "invalid_grant"}"#) }
        let expired = GoogleTokenProvider(credential: credential(issuedAt: issued), oauth: client, now: { issued.addingTimeInterval(8 * 86_400) })
        await #expect {
            _ = try await expired.accessToken(forceRefresh: false)
        } throws: { error in
            guard case MailProviderError.reauthenticationRequired(let reason) = error else { return false }
            return reason.contains("Testing mode")
        }

        let revoked = GoogleTokenProvider(credential: credential(issuedAt: issued), oauth: client, now: { issued.addingTimeInterval(86_400) })
        await #expect {
            _ = try await revoked.accessToken(forceRefresh: false)
        } throws: { error in
            guard case MailProviderError.reauthenticationRequired(let reason) = error else { return false }
            return reason.contains("revoked") && !reason.contains("Testing")
        }
    }

    @Test func persistsRotatedRefreshTokens() async throws {
        let (client, _, _) = try oauth { _ in .ok(#"{"access_token": "a", "expires_in": 3600, "refresh_token": "1//rotated"}"#) }
        let saved = Counter()
        final class Box: @unchecked Sendable { var value: GoogleCredential? }
        let box = Box()
        let tokens = GoogleTokenProvider(credential: credential(issuedAt: .now), oauth: client, onCredentialChange: { credential in
            _ = saved.next()
            box.value = credential
        })
        _ = try await tokens.accessToken(forceRefresh: false)
        #expect(box.value?.refreshToken == "1//rotated")
    }

    @Test func mapsOfflineRefreshToOffline() async throws {
        let (client, _, _) = try oauth { _ in .failure(.notConnectedToInternet) }
        let tokens = GoogleTokenProvider(credential: credential(issuedAt: .now), oauth: client)
        await #expect(throws: MailProviderError.offline) { _ = try await tokens.accessToken(forceRefresh: false) }
    }
}

@Suite("Gmail account connection")
struct GmailAccountConnectorTests {
    struct FakeAuthenticator: WebAuthenticator {
        let respond: @Sendable (URL) throws -> URL
        func authenticate(url: URL, callbackScheme: String) async throws -> URL { try respond(url) }
    }

    static func redirect(for url: URL, code: String = "4/0Ab") -> URL {
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
        return URL(string: "com.googleusercontent.apps.1234567890-abcdefghij:/oauth2redirect?state=\(state)&code=\(code)")!
    }

    @Test func connectsAndStoresCredentialInSecretStore() async throws {
        let (session, id) = StubURLProtocol.session { request in
            if request.url == GoogleOAuthConfiguration.tokenEndpoint { return .ok(tokenJSON) }
            return .ok(#"{"emailAddress": "Me@Example.com", "historyId": "1"}"#)
        }
        let secrets = InMemorySecretStore()
        let connector = GmailAccountConnector(
            oauth: GoogleOAuthClient(configuration: try GoogleOAuthConfiguration(clientID: clientID), session: session),
            authenticator: FakeAuthenticator { Self.redirect(for: $0) },
            credentials: GoogleCredentialStore(store: secrets), session: session)

        let account = try await connector.connect()
        #expect(account.accountID == "gmail:me@example.com")
        #expect(account.emailAddress == "Me@Example.com")
        let stored = try GoogleCredentialStore(store: secrets).credential(accountID: account.accountID)
        #expect(stored?.refreshToken == "1//refresh")
        #expect(stored?.emailAddress == "Me@Example.com")
        // The profile request used the access token from the exchange, without a refresh.
        let requests = StubURLProtocol.requests(id)
        #expect(requests.count == 2)
        #expect(requests[1].headers["Authorization"] == "Bearer ya29.access")
    }

    @Test func rejectsGrantWithoutGmailScopeAndRevokesIt() async throws {
        let (session, id) = StubURLProtocol.session { request in
            if request.url == GoogleOAuthConfiguration.tokenEndpoint {
                return .ok(#"{"access_token": "a", "expires_in": 3600, "refresh_token": "1//r", "scope": "openid"}"#)
            }
            return .ok("{}")
        }
        let secrets = InMemorySecretStore()
        let connector = GmailAccountConnector(
            oauth: GoogleOAuthClient(configuration: try GoogleOAuthConfiguration(clientID: clientID), session: session),
            authenticator: FakeAuthenticator { Self.redirect(for: $0) },
            credentials: GoogleCredentialStore(store: secrets), session: session)
        await #expect(throws: GoogleAuthError.insufficientScope) { _ = try await connector.connect() }
        #expect(StubURLProtocol.requests(id).last?.url == GoogleOAuthConfiguration.revocationEndpoint)
        #expect(try secrets.data(for: "google-oauth.v1.gmail:me@example.com") == nil)
    }

    @Test func propagatesCancellation() async throws {
        let (session, id) = StubURLProtocol.session { _ in .ok("{}") }
        let connector = GmailAccountConnector(
            oauth: GoogleOAuthClient(configuration: try GoogleOAuthConfiguration(clientID: clientID), session: session),
            authenticator: FakeAuthenticator { _ in throw GoogleAuthError.cancelled },
            credentials: GoogleCredentialStore(store: InMemorySecretStore()), session: session)
        await #expect(throws: GoogleAuthError.cancelled) { _ = try await connector.connect() }
        #expect(StubURLProtocol.requests(id).isEmpty)
    }
}
