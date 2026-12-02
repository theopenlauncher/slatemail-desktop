import Foundation
import SlateMailDomain

/// Checks that an on-device provider's endpoint really is on this Mac, so "On this Mac" stays true.
public enum LocalEndpoint {
    /// Parses and validates a base URL for an on-device HTTP provider. Only loopback hosts are accepted.
    public static func validate(_ text: String, provider: AIProviderKind) throws(AIProviderError) -> URL {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil, components.user == nil,
              let url = components.url else {
            throw .invalidEndpoint(provider: provider, endpoint: trimmed)
        }
        guard isLoopback(host) else { throw .endpointNotLocal(provider: provider, endpoint: trimmed) }
        return url
    }

    static func isLoopback(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) else { return false }
        return octets[0] == "127"
    }
}

/// Shared completion logic for every OpenAI-compatible provider.
struct ChatCompletionRunner: Sendable {
    let client: OpenAICompatibleClient
    var providerPreferences: OpenAICompatibleClient.ProviderPreferences?

    func complete(_ request: AICompletionRequest, modelID: String) async throws(AIProviderError) -> AICompletion {
        var system = request.system
        var responseFormat: OpenAICompatibleClient.ResponseFormat?
        if case .json(let name, let schema) = request.responseFormat {
            system += "\n\n" + StructuredOutput.instructions(for: schema)
            responseFormat = .jsonSchema(name: name, schema: schema)
        }
        var body = OpenAICompatibleClient.ChatRequest(
            model: modelID,
            messages: [.init(role: "system", content: system), .init(role: "user", content: request.prompt)],
            temperature: request.temperature, maxTokens: request.maxOutputTokens,
            responseFormat: responseFormat, provider: providerPreferences)

        let response: OpenAICompatibleClient.ChatResponse
        do throws(AIProviderError) {
            response = try await client.chatCompletion(body)
        } catch .server(_, 400, let detail) where responseFormat != nil && Self.rejectsResponseFormat(detail) {
            // Some runtime builds don't accept `response_format`. Ask the same model again with the schema in the
            // instructions only; the answer is validated locally either way. Provider and model never change.
            body.responseFormat = nil
            response = try await client.chatCompletion(body)
        }

        guard let choice = response.choices.first else {
            throw .invalidResponse(provider: client.provider, detail: "The response contained no answer.")
        }
        let text = Self.stripReasoning(choice.message.content ?? "")
        guard !text.isEmpty else {
            throw .invalidResponse(provider: client.provider, detail: "The model returned an empty answer.")
        }
        let finish: AICompletion.FinishReason = switch choice.finishReason {
        case "stop", "eos", nil: .stop
        case "length": .length
        default: .other
        }
        return AICompletion(text: text, providerKind: client.provider, modelID: modelID, finishReason: finish,
                            promptTokens: response.usage?.promptTokens, completionTokens: response.usage?.completionTokens)
    }

    static func rejectsResponseFormat(_ detail: String?) -> Bool {
        let lowered = (detail ?? "").lowercased()
        return lowered.contains("response_format") || lowered.contains("json_schema") || lowered.contains("grammar")
    }

    /// Removes `<think>…</think>` blocks that reasoning models emit before their answer.
    static func stripReasoning(_ text: String) -> String {
        var result = text
        while let open = result.range(of: "<think>"), let close = result.range(of: "</think>", range: open.upperBound..<result.endIndex) {
            result.removeSubrange(open.lowerBound..<close.upperBound)
        }
        if result.hasPrefix("<think>") { result = "" }  // Unterminated thinking: no answer was produced.
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Jan, Ollama and LM Studio: OpenAI-compatible servers on this Mac.
public struct LocalHTTPProvider: AIProvider {
    public let kind: AIProviderKind
    let client: OpenAICompatibleClient

    /// - Parameter apiKey: optional; Jan's Local API Server can require one.
    public init(kind: AIProviderKind, baseURL: String?, apiKey: String?, session: URLSession) throws(AIProviderError) {
        precondition([.jan, .ollama, .lmStudio].contains(kind), "LocalHTTPProvider serves Jan, Ollama and LM Studio only")
        let text = baseURL ?? kind.defaultBaseURL?.absoluteString ?? ""
        let url = try LocalEndpoint.validate(text, provider: kind)
        self.kind = kind
        self.client = OpenAICompatibleClient(provider: kind, baseURL: url, apiKey: apiKey, session: session)
    }

    public func availability() async -> AIAvailability {
        do {
            _ = try await client.listModels()
            return .available
        } catch {
            return .unavailable(error)
        }
    }

    public func listModels() async throws(AIProviderError) -> [AIModelInfo] {
        switch kind {
        case .ollama: try await ollamaModels()
        case .lmStudio: try await lmStudioModels()
        default:
            // Jan lists its built-in embedding model alongside chat models without saying which is which; it can't chat.
            try await client.listModels()
                .filter { !Self.looksLikeEmbeddingModel($0.id) }
                .map { AIModelInfo(id: $0.id, displayName: $0.name, contextLength: $0.contextLength) }
        }
    }

    public func complete(_ request: AICompletionRequest, modelID: String) async throws(AIProviderError) -> AICompletion {
        try await ChatCompletionRunner(client: client).complete(request, modelID: modelID)
    }

    static func looksLikeEmbeddingModel(_ id: String) -> Bool {
        let lowered = id.lowercased()
        return lowered.contains("embed") || lowered.contains("sentence-transformer")
    }

    /// The server root without the `/v1` API prefix, for runtime-specific endpoints.
    var rootURL: URL {
        client.baseURL.lastPathComponent == "v1" ? client.baseURL.deletingLastPathComponent() : client.baseURL
    }

    // MARK: Ollama: /api/tags lists installed models, /api/ps the ones in memory. Ollama loads models on demand.

    struct OllamaTags: Decodable {
        struct Model: Decodable {
            struct Details: Decodable {
                let family: String?
                let parameterSize: String?
                enum CodingKeys: String, CodingKey {
                    case family
                    case parameterSize = "parameter_size"
                }
            }
            let name: String
            let details: Details?
        }
        let models: [Model]
    }

    private func ollamaModels() async throws(AIProviderError) -> [AIModelInfo] {
        let tags: OllamaTags
        do throws(AIProviderError) {
            tags = try await client.get("", absoluteURL: rootURL.appending(path: "api/tags"))
        } catch .endpointNotFound {
            // A proxy that only forwards /v1: fall back to the standard listing.
            return try await client.listModels().filter { !Self.looksLikeEmbeddingModel($0.id) }.map { AIModelInfo(id: $0.id, displayName: $0.name) }
        }
        // Best effort: /api/ps only adds the "loaded" hint. Without it, every model still loads on first use.
        let running: Set<String>
        do {
            let ps: OllamaTags = try await client.get("", absoluteURL: rootURL.appending(path: "api/ps"))
            running = Set(ps.models.map(\.name))
        } catch {
            running = []
        }
        return tags.models
            .filter { !($0.details?.family ?? "").lowercased().contains("bert") }  // Embedding-only models can't chat.
            .map { AIModelInfo(id: $0.name, loadState: running.contains($0.name) ? .loaded : .notLoaded) }
    }

    // MARK: LM Studio: /api/v0/models reports type and load state.

    struct LMStudioModels: Decodable {
        struct Model: Decodable {
            let id: String
            let type: String?
            let state: String?
            let maxContextLength: Int?
            enum CodingKeys: String, CodingKey {
                case id, type, state
                case maxContextLength = "max_context_length"
            }
        }
        let data: [Model]
    }

    private func lmStudioModels() async throws(AIProviderError) -> [AIModelInfo] {
        do throws(AIProviderError) {
            let response: LMStudioModels = try await client.get("", absoluteURL: rootURL.appending(path: "api/v0/models"))
            return response.data
                .filter { $0.type != "embeddings" }
                .map { model in
                    let state: AIModelInfo.LoadState = switch model.state {
                    case "loaded": .loaded
                    case "not-loaded": .notLoaded
                    default: .unknown
                    }
                    return AIModelInfo(id: model.id, loadState: state, contextLength: model.maxContextLength)
                }
        } catch .endpointNotFound {
            return try await client.listModels().filter { !Self.looksLikeEmbeddingModel($0.id) }.map { AIModelInfo(id: $0.id, displayName: $0.name) }
        }
    }
}
