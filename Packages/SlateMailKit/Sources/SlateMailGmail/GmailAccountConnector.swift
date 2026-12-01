import Foundation
import SlateMailDomain
import SlateMailEmail
import SlateMailSecurity

/// Presents Google's sign-in page and returns the redirect URL. The app opens it in the user's default browser
/// (never an embedded web view) and receives the redirect through its registered URL scheme; tests use a fake.
public protocol WebAuthenticator: Sendable {
    /// Throws `GoogleAuthError.cancelled` when the user closes the sheet.
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

/// The result of connecting a Gmail account.
public struct ConnectedGmailAccount: Sendable {
    public let accountID: String
    public let emailAddress: String
    public let credential: GoogleCredential
    /// The access token obtained during sign-in, so the first sync doesn't need a refresh.
    public let initialAccessToken: (token: String, expiresAt: Date)
}

/// Runs the whole sign-in: authorization (PKCE) → code exchange → scope check → profile → Keychain.
public struct GmailAccountConnector: Sendable {
    private let oauth: GoogleOAuthClient
    private let authenticator: any WebAuthenticator
    private let credentials: GoogleCredentialStore
    private let session: URLSession
    private let now: @Sendable () -> Date

    public init(oauth: GoogleOAuthClient, authenticator: any WebAuthenticator, credentials: GoogleCredentialStore,
                session: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.oauth = oauth
        self.authenticator = authenticator
        self.credentials = credentials
        self.session = session
        self.now = now
    }

    /// The local account ID for a Gmail address. Deterministic, so reconnecting the same address reuses local data.
    public static func accountID(for emailAddress: String) -> String {
        "gmail:" + emailAddress.lowercased()
    }

    public func connect(loginHint: String? = nil) async throws -> ConnectedGmailAccount {
        let request = try oauth.makeAuthorizationRequest(loginHint: loginHint)
        let callback: URL
        do {
            callback = try await authenticator.authenticate(url: request.url, callbackScheme: oauth.configuration.callbackScheme)
        } catch let error as GoogleAuthError {
            throw error
        } catch is CancellationError {
            throw GoogleAuthError.cancelled
        }
        let code = try oauth.authorizationCode(from: callback, expectedState: request.state)
        let issuedAt = now()
        let tokenResponse = try await oauth.exchange(code: code, pkce: request.pkce)

        // With granular consent the user can untick Gmail access; check what was actually granted.
        guard Set(oauth.configuration.scopes).isSubset(of: tokenResponse.grantedScopes) else {
            if let refresh = tokenResponse.refreshToken {
                try? await oauth.revoke(token: refresh)  // Best effort: don't keep a grant we can't use.
            }
            throw GoogleAuthError.insufficientScope
        }
        guard let refreshToken = tokenResponse.refreshToken else { throw GoogleAuthError.missingRefreshToken }

        var credential = GoogleCredential(emailAddress: "", refreshToken: refreshToken,
                                          scopes: oauth.configuration.scopes, issuedAt: issuedAt)
        let accessToken = (token: tokenResponse.accessToken,
                           expiresAt: issuedAt.addingTimeInterval(TimeInterval(tokenResponse.expiresIn)))
        let tokens = GoogleTokenProvider(credential: credential, oauth: oauth, initialAccessToken: accessToken, now: now)
        let profile = try await GmailProvider(tokens: tokens, session: session).profile()

        credential.emailAddress = profile.emailAddress
        let accountID = Self.accountID(for: profile.emailAddress)
        try credentials.save(credential, accountID: accountID)
        return ConnectedGmailAccount(accountID: accountID, emailAddress: profile.emailAddress, credential: credential,
                                     initialAccessToken: accessToken)
    }
}
