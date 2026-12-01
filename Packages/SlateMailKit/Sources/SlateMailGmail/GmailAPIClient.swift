import Foundation
import OSLog
import SlateMailEmail

/// Authenticated, retrying GET requests against the Gmail REST API.
///
/// - 401: refresh the access token and retry once; a second 401 means the user must sign in again.
/// - 429, 5xx and 403 rate-limit reasons: exponential backoff with jitter (`RetryPolicy`), honouring `Retry-After`.
/// - Transient network errors (timeouts, dropped connections): retried; "not connected" fails fast as `.offline`.
/// - 404: `.notFound` (callers map it, e.g. to `.cursorExpired` for history).
struct GmailAPIClient: Sendable {
    static let defaultBaseURL = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!

    let session: URLSession
    let tokens: any AccessTokenProviding
    let retryPolicy: RetryPolicy
    let sleeper: any Sleeper
    let baseURL: URL
    private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "GmailAPI")

    init(session: URLSession, tokens: any AccessTokenProviding, retryPolicy: RetryPolicy = .default,
         sleeper: any Sleeper = TaskSleeper(), baseURL: URL = GmailAPIClient.defaultBaseURL) {
        self.session = session
        self.tokens = tokens
        self.retryPolicy = retryPolicy
        self.sleeper = sleeper
        self.baseURL = baseURL
    }

    func get<Response: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = [], as type: Response.Type = Response.self) async throws(MailProviderError) -> Response {
        let data = try await getData(path, query: query)
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            logger.error("Undecodable Gmail response for \(path.split(separator: "/").first.map(String.init) ?? "", privacy: .public): \(String(describing: error), privacy: .public)")
            throw .invalidResponse("The \(Response.self) response had an unexpected format.")
        }
    }

    func getData(_ path: String, query: [URLQueryItem]) async throws(MailProviderError) -> Data {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw .invalidResponse("Invalid request URL.") }

        var refreshedAfter401 = false
        return try await retryPolicy.execute(sleeper: sleeper) { (_: Int) async throws(MailProviderError) -> RetryOutcome<Data> in
            let token = try await tokens.accessToken(forceRefresh: false)
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let response: HTTPURLResponse
            do {
                let (body, urlResponse) = try await session.data(for: request)
                guard let http = urlResponse as? HTTPURLResponse else { throw MailProviderError.invalidResponse("Not an HTTP response.") }
                data = body
                response = http
            } catch let error as MailProviderError {
                throw error
            } catch let error as URLError {
                switch error.code {
                case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                    throw .offline
                case .cancelled:
                    throw .cancelled
                case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                     .secureConnectionFailed, .badServerResponse:
                    return .retry(after: nil, error: .network(error.localizedDescription))
                default:
                    throw .network(error.localizedDescription)
                }
            } catch is CancellationError {
                throw .cancelled
            } catch {
                throw .network(error.localizedDescription)
            }

            switch response.statusCode {
            case 200..<300:
                return .success(data)
            case 401:
                if refreshedAfter401 {
                    throw .reauthenticationRequired("Gmail rejected SlateMail's sign-in. Connect your account again.")
                }
                refreshedAfter401 = true
                _ = try await tokens.accessToken(forceRefresh: true)
                return .retry(after: 0, error: .reauthenticationRequired("Gmail rejected SlateMail's sign-in. Connect your account again."))
            case 404:
                throw .notFound
            case 429:
                return .retry(after: Self.retryAfter(response), error: .unavailable(status: 429))
            case 500, 502, 503, 504:
                return .retry(after: Self.retryAfter(response), error: .unavailable(status: response.statusCode))
            case 403:
                let envelope = try? JSONDecoder().decode(GmailErrorEnvelope.self, from: data)  // Body format is best-effort.
                let reasons = Set(envelope?.error.errors?.compactMap(\.reason) ?? [])
                if !reasons.isDisjoint(with: ["rateLimitExceeded", "userRateLimitExceeded", "backendError"]) {
                    return .retry(after: Self.retryAfter(response), error: .unavailable(status: 403))
                }
                if reasons.contains("insufficientPermissions") || envelope?.error.status == "PERMISSION_DENIED" {
                    throw .forbidden("SlateMail doesn't have permission to read this mailbox. Connect your account again and allow access to Gmail.")
                }
                throw .forbidden(envelope?.error.message ?? "Access denied.")
            default:
                let envelope = try? JSONDecoder().decode(GmailErrorEnvelope.self, from: data)  // Body format is best-effort.
                throw .server(status: response.statusCode, message: envelope?.error.message ?? "Unexpected response.")
            }
        }
    }

    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = TimeInterval(value.trimmingCharacters(in: .whitespaces)) { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }
}
