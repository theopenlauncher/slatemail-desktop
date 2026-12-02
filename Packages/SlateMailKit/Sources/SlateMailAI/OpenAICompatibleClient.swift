import Foundation
import OSLog
import SlateMailDomain

/// HTTP client for the OpenAI-compatible API shared by Jan, Ollama, LM Studio and OpenRouter.
///
/// It performs no retries: a local runtime that's down should say so at once, and cloud rate limits are reported
/// with their `Retry-After` so the user decides. Logs carry only the provider, path and status; never prompts,
/// email content, responses or keys.
public struct OpenAICompatibleClient: Sendable {
    public let provider: AIProviderKind
    public let baseURL: URL
    private let apiKey: String?
    private let session: URLSession
    private let extraHeaders: [String: String]
    /// Applies to listing and availability checks.
    public var shortTimeout: TimeInterval = 8
    /// Applies to completions. Generation on a laptop can take minutes for long prompts.
    public var completionTimeout: TimeInterval = 180

    private static let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "AIHTTP")

    public init(provider: AIProviderKind, baseURL: URL, apiKey: String?, session: URLSession, extraHeaders: [String: String] = [:]) {
        self.provider = provider
        self.baseURL = baseURL
        self.apiKey = apiKey.flatMap { $0.isEmpty ? nil : $0 }
        self.session = session
        self.extraHeaders = extraHeaders
    }

    // MARK: API

    /// `GET /models`.
    public func listModels() async throws(AIProviderError) -> [ModelsResponse.Model] {
        let response: ModelsResponse = try await get("models")
        return response.data
    }

    /// `POST /chat/completions` (non-streaming).
    public func chatCompletion(_ body: ChatRequest) async throws(AIProviderError) -> ChatResponse {
        try await send(path: "chat/completions", method: "POST", body: body, timeout: completionTimeout, model: body.model)
    }

    /// `GET` a path relative to the base URL (or an absolute URL), decoding JSON.
    public func get<T: Decodable>(_ path: String, absoluteURL: URL? = nil, timeout: TimeInterval? = nil) async throws(AIProviderError) -> T {
        try await send(path: path, absoluteURL: absoluteURL, method: "GET", body: Optional<Empty>.none,
                       timeout: timeout ?? shortTimeout, model: nil)
    }

    // MARK: Transport

    struct Empty: Encodable {}

    private func send<Body: Encodable, T: Decodable>(
        path: String, absoluteURL: URL? = nil, method: String, body: Body?, timeout: TimeInterval, model: String?
    ) async throws(AIProviderError) -> T {
        let url = absoluteURL ?? baseURL.appending(path: path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        for (name, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try JSONEncoder().encode(body)
            } catch {
                throw .invalidResponse(provider: provider, detail: "Couldn't encode the request: \(error)")
            }
        }

        let started = ContinuousClock.now
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            Self.logger.error("\(provider.rawValue, privacy: .public) \(method, privacy: .public) \(url.path, privacy: .public) failed: URLError \(error.code.rawValue, privacy: .public)")
            throw map(error)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .network(provider: provider, detail: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw .invalidResponse(provider: provider, detail: "Not an HTTP response.")
        }
        let elapsed = ContinuousClock.now - started
        Self.logger.info("\(provider.rawValue, privacy: .public) \(method, privacy: .public) \(url.path, privacy: .public) → \(http.statusCode, privacy: .public) in \(elapsed.formatted(.units(allowed: [.seconds, .milliseconds])), privacy: .public)")

        guard (200..<300).contains(http.statusCode) else {
            throw mapStatus(http, data: data, path: path, model: model)
        }
        // Some servers report errors in a 200 body.
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data), let message = envelope.message,  // Probe only.
           (try? JSONDecoder().decode(T.self, from: data)) == nil {  // Probe only: a successful decode wins.
            throw classify(status: 200, message: message, path: path, model: model)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw .invalidResponse(provider: provider, detail: "Unexpected response from \(url.path): \(Self.describe(error))")
        }
    }

    private var endpoint: String { baseURL.absoluteString }

    func map(_ error: URLError) -> AIProviderError {
        switch error.code {
        case .cancelled:
            return .cancelled
        case .timedOut:
            return .timeout(provider: provider)
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .resourceUnavailable:
            if provider.locality == .onDevice { return .serverNotRunning(provider: provider, endpoint: endpoint) }
            return error.code == .networkConnectionLost
                ? .network(provider: provider, detail: error.localizedDescription)
                : .network(provider: provider, detail: "Couldn't connect to \(baseURL.host() ?? endpoint).")
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return provider.locality == .onDevice
                ? .serverNotRunning(provider: provider, endpoint: endpoint)
                : .offline
        case .appTransportSecurityRequiresSecureConnection:
            return .invalidEndpoint(provider: provider, endpoint: endpoint)
        case .badURL, .unsupportedURL:
            return .invalidEndpoint(provider: provider, endpoint: endpoint)
        case .badServerResponse, .cannotParseResponse, .zeroByteResource:
            return .invalidResponse(provider: provider, detail: error.localizedDescription)
        default:
            return .network(provider: provider, detail: error.localizedDescription)
        }
    }

    func mapStatus(_ response: HTTPURLResponse, data: Data, path: String, model: String?) -> AIProviderError {
        let message = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.message  // Error bodies vary; absent is fine.
            ?? String(data: data.prefix(500), encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
        if response.statusCode == 429 {
            return .rateLimited(provider: provider, retryAfter: Self.retryAfter(response))
        }
        return classify(status: response.statusCode, message: message, path: path, model: model)
    }

    /// Maps a failure to a typed error. Runtimes word things differently; these patterns come from Jan (llama.cpp),
    /// Ollama, LM Studio and OpenRouter responses.
    func classify(status: Int, message: String?, path: String, model: String?) -> AIProviderError {
        let lowered = (message ?? "").lowercased()
        let modelName = model ?? "selected model"
        switch status {
        case 401:
            return .authenticationFailed(provider: provider, detail: message)
        case 403 where !lowered.contains("moderation") && !lowered.contains("flagged"):
            return .authenticationFailed(provider: provider, detail: message)
        case 402:
            return .insufficientCredits(provider: provider)
        case 403:
            return .refused(provider: provider, detail: message)
        case 408, 504:
            return .timeout(provider: provider)
        case 429:
            return .rateLimited(provider: provider, retryAfter: nil)
        default:
            break
        }
        if lowered.contains("data policy") || lowered.contains("zero data retention") || lowered.contains("data_collection") {
            return .noEndpointMatchesDataPolicy(provider: provider, model: modelName)
        }
        if lowered.contains("context length") || lowered.contains("context window") || lowered.contains("context_length")
            || lowered.contains("context size") || lowered.contains("context_size")
            || lowered.contains("too many tokens") || lowered.contains("exceeds the context") || lowered.contains("maximum context") {
            return .contextTooLong(provider: provider)
        }
        if lowered.contains("not loaded") || lowered.contains("no models loaded") || lowered.contains("no model loaded")
            || lowered.contains("model is not running") || lowered.contains("failed to load") || lowered.contains("not running") {
            return .modelNotLoaded(provider: provider, model: modelName, detail: message)
        }
        if status == 404 {
            if model != nil, lowered.contains("model") || lowered.contains("not found") || lowered.contains("no endpoints") {
                return .modelNotFound(provider: provider, model: modelName)
            }
            return .endpointNotFound(provider: provider, endpoint: endpoint)
        }
        // Jan: {"error":{"code":400,"message":"unknown engine route: <model>"}}.
        if model != nil, lowered.contains("unknown engine route") || lowered.contains("unknown model") {
            return .modelNotFound(provider: provider, model: modelName)
        }
        if status == 400, model != nil, lowered.contains("model") && (lowered.contains("not found") || lowered.contains("does not exist")
            || lowered.contains("not a valid model") || lowered.contains("invalid model")) {
            return .modelNotFound(provider: provider, model: modelName)
        }
        return .server(provider: provider, status: status, detail: message)
    }

    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) else { return nil }
        if let seconds = TimeInterval(value) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }

    private static func describe(_ error: any Error) -> String {
        guard let decoding = error as? DecodingError else { return String(describing: error) }
        switch decoding {
        case .keyNotFound(let key, _): return "missing \"\(key.stringValue)\""
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return context.codingPath.map(\.stringValue).joined(separator: ".") + ": " + context.debugDescription
        @unknown default: return String(describing: error)
        }
    }
}

// MARK: - Wire types

extension OpenAICompatibleClient {
    public struct ModelsResponse: Decodable, Sendable {
        public struct Model: Decodable, Sendable {
            public let id: String
            public let name: String?
            public let contextLength: Int?

            enum CodingKeys: String, CodingKey {
                case id, name
                case contextLength = "context_length"
            }
        }

        public let data: [Model]
    }

    public struct ChatMessage: Codable, Sendable, Equatable {
        public let role: String
        public let content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public struct ResponseFormat: Encodable, Sendable {
        struct Schema: Encodable, Sendable {
            let name: String
            let strict: Bool
            let schema: JSONValue
        }

        let type: String
        let jsonSchema: Schema?

        enum CodingKeys: String, CodingKey {
            case type
            case jsonSchema = "json_schema"
        }

        public static func jsonSchema(name: String, schema: JSONSchema) -> ResponseFormat {
            ResponseFormat(type: "json_schema", jsonSchema: Schema(name: name, strict: true, schema: schema.jsonObject))
        }
    }

    /// OpenRouter provider routing preferences (https://openrouter.ai/docs: provider routing).
    public struct ProviderPreferences: Encodable, Sendable, Equatable {
        /// "deny": only route to endpoints that don't store or train on prompts.
        public let dataCollection: String
        /// Only route to zero-data-retention endpoints.
        public let zdr: Bool?

        enum CodingKeys: String, CodingKey {
            case dataCollection = "data_collection"
            case zdr
        }
    }

    public struct ChatRequest: Encodable, Sendable {
        public let model: String
        public let messages: [ChatMessage]
        public let temperature: Double
        public let maxTokens: Int
        public let stream: Bool = false
        public var responseFormat: ResponseFormat?
        public var provider: ProviderPreferences?

        enum CodingKeys: String, CodingKey {
            case model, messages, temperature, stream, provider
            case maxTokens = "max_tokens"
            case responseFormat = "response_format"
        }

        public init(model: String, messages: [ChatMessage], temperature: Double, maxTokens: Int,
                    responseFormat: ResponseFormat? = nil, provider: ProviderPreferences? = nil) {
            self.model = model
            self.messages = messages
            self.temperature = temperature
            self.maxTokens = maxTokens
            self.responseFormat = responseFormat
            self.provider = provider
        }
    }

    public struct ChatResponse: Decodable, Sendable {
        public struct Choice: Decodable, Sendable {
            public struct Message: Decodable, Sendable {
                public let content: String?
                /// Reasoning models (Qwen 3, DeepSeek R1…) served by some runtimes put their thinking here.
                public let reasoningContent: String?

                enum CodingKeys: String, CodingKey {
                    case content
                    case reasoningContent = "reasoning_content"
                }
            }

            public let message: Message
            public let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }

        public struct Usage: Decodable, Sendable {
            public let promptTokens: Int?
            public let completionTokens: Int?

            enum CodingKeys: String, CodingKey {
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
            }
        }

        public let model: String?
        public let choices: [Choice]
        public let usage: Usage?
    }

    /// `{"error": {"message": …}}` (OpenAI, OpenRouter, Ollama), `{"error": "…"}` (Ollama native, LM Studio),
    /// or `{"message": …}` (Jan).
    struct ErrorEnvelope: Decodable {
        let message: String?

        enum CodingKeys: String, CodingKey { case error, message, detail }
        enum NestedKeys: String, CodingKey { case message }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let nested = try? container.nestedContainer(keyedBy: NestedKeys.self, forKey: .error),  // Shape probe.
               let message = try? nested.decode(String.self, forKey: .message) {  // Shape probe.
                self.message = message
            } else if let message = try? container.decode(String.self, forKey: .error) {  // Shape probe.
                self.message = message
            } else if let message = try? container.decode(String.self, forKey: .detail) {  // Shape probe.
                self.message = message
            } else if container.contains(.error) || container.contains(.detail) {
                self.message = try? container.decode(String.self, forKey: .message)  // Shape probe.
            } else {
                // A bare {"message": …} is only an error when there's nothing else; success bodies never use it alone.
                let all = try decoder.container(keyedBy: AnyKey.self)
                self.message = all.allKeys.count == 1 ? try? container.decode(String.self, forKey: .message) : nil  // Shape probe.
            }
        }
    }

    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }
}
