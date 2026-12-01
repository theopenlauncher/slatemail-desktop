import Foundation
import OSLog
import SlateMailEmail
import SlateMailSecurity

/// What SlateMail keeps to stay signed in. Stored only in the Keychain (via `SecretStore`), never in the database
/// or `UserDefaults`. Access tokens are never persisted.
public struct GoogleCredential: Codable, Sendable, Equatable {
    public var emailAddress: String
    public var refreshToken: String
    public var scopes: [String]
    /// When Google issued the refresh token. Used to explain Testing-mode expiry (7 days).
    public var issuedAt: Date

    public init(emailAddress: String, refreshToken: String, scopes: [String], issuedAt: Date) {
        self.emailAddress = emailAddress
        self.refreshToken = refreshToken
        self.scopes = scopes
        self.issuedAt = issuedAt
    }
}

public struct GoogleCredentialStore: Sendable {
    private let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    static func key(accountID: String) -> String { "google-oauth.v1.\(accountID)" }

    public func credential(accountID: String) throws -> GoogleCredential? {
        guard let data = try store.data(for: Self.key(accountID: accountID)) else { return nil }
        return try JSONDecoder().decode(GoogleCredential.self, from: data)
    }

    public func save(_ credential: GoogleCredential, accountID: String) throws {
        try store.set(try JSONEncoder().encode(credential), for: Self.key(accountID: accountID))
    }

    public func delete(accountID: String) throws {
        try store.delete(Self.key(accountID: accountID))
    }
}

/// Supplies bearer tokens to the Gmail client.
public protocol AccessTokenProviding: Sendable {
    /// A valid access token. `forceRefresh` discards the cached token (after a 401).
    func accessToken(forceRefresh: Bool) async throws(MailProviderError) -> String
}

/// Caches the short-lived access token in memory and refreshes it with the stored refresh token.
/// Concurrent callers share one refresh.
public actor GoogleTokenProvider: AccessTokenProviding {
    private var credential: GoogleCredential
    private let oauth: GoogleOAuthClient
    private let onCredentialChange: @Sendable (GoogleCredential) -> Void
    private let now: @Sendable () -> Date
    private var cached: (token: String, expiresAt: Date)?
    private var refreshTask: Task<(String, Date), any Error>?
    private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "GoogleAuth")

    /// Refresh-token age after which an `invalid_grant` is most likely Testing-mode expiry.
    static let testingModeLifetime: TimeInterval = 7 * 86_400

    public init(credential: GoogleCredential, oauth: GoogleOAuthClient,
                initialAccessToken: (token: String, expiresAt: Date)? = nil,
                onCredentialChange: @escaping @Sendable (GoogleCredential) -> Void = { _ in },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.credential = credential
        self.oauth = oauth
        self.cached = initialAccessToken
        self.onCredentialChange = onCredentialChange
        self.now = now
    }

    public func accessToken(forceRefresh: Bool) async throws(MailProviderError) -> String {
        if !forceRefresh, let cached, cached.expiresAt.timeIntervalSince(now()) > 60 {
            return cached.token
        }
        if forceRefresh { cached = nil }
        let task: Task<(String, Date), any Error>
        if let refreshTask {
            task = refreshTask
        } else {
            let oauth = self.oauth
            let refreshToken = credential.refreshToken
            let start = now()
            task = Task {
                let response = try await oauth.refresh(refreshToken: refreshToken)
                self.adoptRotatedRefreshToken(response.refreshToken)
                return (response.accessToken, start.addingTimeInterval(TimeInterval(response.expiresIn)))
            }
            refreshTask = task
        }
        defer { refreshTask = nil }
        do {
            let (token, expiresAt) = try await task.value
            cached = (token, expiresAt)
            return token
        } catch let error as GoogleAuthError {
            throw map(error)
        } catch {
            throw .network(error.localizedDescription)
        }
    }

    private func adoptRotatedRefreshToken(_ token: String?) {
        guard let token, token != credential.refreshToken else { return }
        credential.refreshToken = token
        credential.issuedAt = now()
        onCredentialChange(credential)
    }

    private func map(_ error: GoogleAuthError) -> MailProviderError {
        switch error {
        case .invalidGrant:
            let age = now().timeIntervalSince(credential.issuedAt)
            logger.notice("Refresh token rejected (age \(Int(age / 3600)) h).")
            if age >= Self.testingModeLifetime - 3600 {
                return .reauthenticationRequired(
                    "Your Google sign-in expired. Google expires sign-ins after 7 days while an OAuth app is in Testing mode. Connect your account again.")
            }
            return .reauthenticationRequired("Your Google sign-in was revoked or has expired. Connect your account again.")
        case .offline:
            return .offline
        case .network(let detail):
            return .network(detail)
        case .tokenEndpoint(let status, _) where status >= 500:
            return .unavailable(status: status)
        case .cancelled:
            return .cancelled
        default:
            return .reauthenticationRequired(error.localizedDescription)
        }
    }
}
