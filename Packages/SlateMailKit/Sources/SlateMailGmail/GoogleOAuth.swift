import CryptoKit
import Foundation
import Security
import SlateMailEmail

/// Google OAuth settings for a native macOS app.
///
/// Google's guidance ("Google Sign-In for iOS and macOS") is that macOS apps use an OAuth client of type **iOS**.
/// That client type has no client secret and redirects to the *reversed client ID* custom scheme
/// (`com.googleusercontent.apps.<id>:/oauth2redirect`), which the app registers as its URL scheme and receives from the browser. PKCE (S256)
/// protects the authorization code. The Desktop client type would need a loopback HTTP listener instead, which the
/// App Sandbox only allows with the incoming-network entitlement.
public struct GoogleOAuthConfiguration: Sendable, Equatable {
    public static let gmailReadOnlyScope = "https://www.googleapis.com/auth/gmail.readonly"
    public static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let revocationEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!
    private static let clientIDSuffix = ".apps.googleusercontent.com"

    public let clientID: String
    /// Milestone 3 only reads mail, so it asks for read-only access. Later milestones that change mail (with the
    /// user's approval) will request `gmail.modify`, which means signing in again.
    public let scopes: [String]

    /// Validates the client ID read from the build configuration.
    public init(clientID rawClientID: String?, scopes: [String] = [GoogleOAuthConfiguration.gmailReadOnlyScope]) throws(GoogleAuthError) {
        let clientID = (rawClientID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // An unexpanded "$(GOOGLE_OAUTH_CLIENT_ID)" means the build setting is missing.
        guard !clientID.isEmpty, !clientID.contains("$(") else { throw .notConfigured }
        let prefix = clientID.dropLast(Self.clientIDSuffix.count)
        guard clientID.hasSuffix(Self.clientIDSuffix), !prefix.isEmpty,
              prefix.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw .invalidClientID
        }
        self.clientID = clientID
        self.scopes = scopes
    }

    /// `1234-abc.apps.googleusercontent.com` → `com.googleusercontent.apps.1234-abc`.
    public var reversedClientID: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    public var callbackScheme: String { reversedClientID }
    public var redirectURI: String { "\(reversedClientID):/oauth2redirect" }
}

/// A PKCE verifier and its S256 challenge (RFC 7636).
public struct PKCE: Sendable, Equatable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = MIME.base64URLEncode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// 32 random bytes → a 43-character base64url verifier (the RFC 7636 minimum length, maximum entropy per character).
    public static func generate() throws(GoogleAuthError) -> PKCE {
        PKCE(verifier: try randomToken(byteCount: 32))
    }

    static func randomToken(byteCount: Int) throws(GoogleAuthError) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) == errSecSuccess else {
            throw .randomGenerationFailed
        }
        return MIME.base64URLEncode(Data(bytes))
    }
}

/// One in-progress authorization: the URL to show the user plus the values needed to finish it.
public struct AuthorizationRequest: Sendable {
    public let url: URL
    public let state: String
    public let pkce: PKCE
}

/// The token endpoint's response.
public struct TokenResponse: Decodable, Sendable, Equatable {
    public let accessToken: String
    public let expiresIn: Int
    public let refreshToken: String?
    public let scope: String?
    public let tokenType: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
        case tokenType = "token_type"
    }

    public var grantedScopes: Set<String> {
        Set((scope ?? "").split(separator: " ").map(String.init))
    }
}

public enum GoogleAuthError: Error, Equatable, Sendable, LocalizedError {
    case notConfigured
    case invalidClientID
    case randomGenerationFailed
    case cancelled
    case accessDenied
    case stateMismatch
    case missingAuthorizationCode
    case authorizationFailed(String)
    /// Google rejected the OAuth client itself (`invalid_client`, `invalid_request`, `unauthorized_client`), almost always
    /// because the client in Google Cloud isn't the iOS type for this app's bundle ID.
    case clientMisconfigured(String)
    case missingRefreshToken
    case insufficientScope
    /// The refresh token was revoked or expired (`invalid_grant`).
    case invalidGrant
    case tokenEndpoint(status: Int, code: String)
    case offline
    case network(String)
    case invalidResponse

    /// Error codes with which Google rejects the OAuth client rather than the user's sign-in.
    static let clientConfigurationErrorCodes: Set<String> = ["invalid_client", "invalid_request", "unauthorized_client"]

    /// The running app's bundle ID, which the iOS-type OAuth client must name.
    private static var bundleIDForMessages: String { Bundle.main.bundleIdentifier ?? "xyz.elipseday.slatemail-desktop" }

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            "No Google OAuth client ID is configured. Add GOOGLE_OAUTH_CLIENT_ID to Config/Secrets.xcconfig and rebuild (see README)."
        case .invalidClientID:
            "The configured Google OAuth client ID doesn't look valid. It should end in “.apps.googleusercontent.com”."
        case .randomGenerationFailed:
            "SlateMail couldn't generate a secure sign-in request."
        case .cancelled:
            "Sign-in was cancelled."
        case .accessDenied:
            "Google sign-in was declined, so SlateMail can't read your mail."
        case .stateMismatch:
            "The sign-in response didn't match the request SlateMail sent, so it was rejected. Try again."
        case .missingAuthorizationCode:
            "Google didn't return an authorization code. Try again."
        case .authorizationFailed(let code):
            "Google sign-in failed (\(code))."
        case .clientMisconfigured(let code):
            "Google rejected SlateMail's OAuth client (\(code)). In Google Cloud Console the client must have application type iOS and bundle ID “\(Self.bundleIDForMessages)”. Put its client ID in Config/Secrets.xcconfig and rebuild (see README, “Setting up Gmail”)."
        case .missingRefreshToken:
            "Google didn't grant offline access, so SlateMail couldn't stay signed in. Remove SlateMail at myaccount.google.com/permissions and connect again."
        case .insufficientScope:
            "SlateMail needs permission to read your Gmail. Connect again and allow “View your email messages and settings”."
        case .invalidGrant:
            "Your Google sign-in has expired or was revoked. Connect your account again."
        case .tokenEndpoint(let status, let code):
            "Google's sign-in service returned an error (HTTP \(status), \(code))."
        case .offline:
            "You're offline. Connect to the internet to sign in to Google."
        case .network(let detail):
            "SlateMail couldn't reach Google. \(detail)"
        case .invalidResponse:
            "Google's sign-in service returned an unexpected response."
        }
    }
}

/// Talks to Google's OAuth endpoints. Holds no tokens itself.
public struct GoogleOAuthClient: Sendable {
    public let configuration: GoogleOAuthConfiguration
    private let session: URLSession

    public init(configuration: GoogleOAuthConfiguration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    public func makeAuthorizationRequest(loginHint: String? = nil) throws(GoogleAuthError) -> AuthorizationRequest {
        let pkce = try PKCE.generate()
        let state = try PKCE.randomToken(byteCount: 16)
        var components = URLComponents(url: GoogleOAuthConfiguration.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: configuration.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // Always show the consent screen so Google issues a fresh refresh token on reconnect.
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        if let loginHint { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        components.queryItems = items
        return AuthorizationRequest(url: components.url!, state: state, pkce: pkce)
    }

    /// Extracts the authorization code from the redirect, checking `state`.
    public func authorizationCode(from callbackURL: URL, expectedState: String) throws(GoogleAuthError) -> String {
        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == expectedState else { throw .stateMismatch }
        if let error = value("error") {
            if error == "access_denied" { throw .accessDenied }
            if GoogleAuthError.clientConfigurationErrorCodes.contains(error) { throw .clientMisconfigured(error) }
            throw .authorizationFailed(error)
        }
        guard let code = value("code"), !code.isEmpty else { throw .missingAuthorizationCode }
        return code
    }

    public func exchange(code: String, pkce: PKCE) async throws(GoogleAuthError) -> TokenResponse {
        try await tokenRequest([
            "code": code,
            "client_id": configuration.clientID,
            "redirect_uri": configuration.redirectURI,
            "grant_type": "authorization_code",
            "code_verifier": pkce.verifier,
        ])
    }

    public func refresh(refreshToken: String) async throws(GoogleAuthError) -> TokenResponse {
        try await tokenRequest([
            "client_id": configuration.clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
        ])
    }

    /// Revokes the grant at Google. Revoking the refresh token also invalidates its access tokens.
    public func revoke(token: String) async throws(GoogleAuthError) {
        let (data, response) = try await post(GoogleOAuthConfiguration.revocationEndpoint, form: ["token": token])
        guard (200..<300).contains(response.statusCode) else {
            let code = Self.errorCode(in: data)
            // Already-invalid tokens are as good as revoked.
            if code == "invalid_token" || code == "invalid_grant" { return }
            throw .tokenEndpoint(status: response.statusCode, code: code)
        }
    }

    private func tokenRequest(_ form: [String: String]) async throws(GoogleAuthError) -> TokenResponse {
        let (data, response) = try await post(GoogleOAuthConfiguration.tokenEndpoint, form: form)
        guard (200..<300).contains(response.statusCode) else {
            let code = Self.errorCode(in: data)
            if code == "invalid_grant" { throw .invalidGrant }
            if GoogleAuthError.clientConfigurationErrorCodes.contains(code) { throw .clientMisconfigured(code) }
            throw .tokenEndpoint(status: response.statusCode, code: code)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw .invalidResponse
        }
    }

    private func post(_ url: URL, form: [String: String]) async throws(GoogleAuthError) -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode(form)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GoogleAuthError.invalidResponse }
            return (data, http)
        } catch let error as GoogleAuthError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: throw .offline
            case .cancelled: throw .cancelled
            default: throw .network(error.localizedDescription)
            }
        } catch {
            throw .network(error.localizedDescription)
        }
    }

    static func formEncode(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
        return Data(body.utf8)
    }

    static func errorCode(in data: Data) -> String {
        struct Body: Decodable { let error: String? }
        // Google's token errors are {"error": "...", "error_description": "..."}; anything else is reported generically.
        return (try? JSONDecoder().decode(Body.self, from: data))?.error ?? "unknown_error"
    }
}
