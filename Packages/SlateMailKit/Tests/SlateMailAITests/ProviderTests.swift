import Foundation
import Testing
import SlateMailDomain
@testable import SlateMailAI

private let request = AICompletionRequest(system: "You summarise email.", prompt: "Summarise M1.", maxOutputTokens: 300,
                                          temperature: 0.1, manifest: .noEmailContent)

private func jan(apiKey: String? = nil, _ handler: @escaping StubURLProtocol.Handler) throws -> (LocalHTTPProvider, String) {
    let (session, id) = StubURLProtocol.session(handler)
    return (try LocalHTTPProvider(kind: .jan, baseURL: nil, apiKey: apiKey, session: session), id)
}

private func expectError(_ expected: AIProviderError, _ body: () async throws(AIProviderError) -> Void) async {
    do {
        try await body()
        Issue.record("Expected \(expected)")
    } catch {
        #expect(error == expected)
    }
}

@Suite("OpenAI-compatible client")
struct OpenAICompatibleClientTests {
    @Test func listsJanModelsFromDefaultEndpoint() async throws {
        let (provider, id) = try jan { _ in .ok(AIFixtures.janModels) }
        let models = try await provider.listModels()
        #expect(models.map(\.id) == ["Qwen3-4B-Instruct-2507-Q4_K_M", "Llama-3.2-3B-Instruct-Q8_0"])
        let sent = try #require(StubURLProtocol.requests(id).first)
        #expect(sent.url.absoluteString == "http://127.0.0.1:1337/v1/models")
        #expect(sent.headers["Authorization"] == nil)
    }

    @Test func sendsBearerKeyWhenConfigured() async throws {
        let (provider, id) = try jan(apiKey: "jan-local-key") { _ in .ok(AIFixtures.janModels) }
        _ = try await provider.listModels()
        #expect(StubURLProtocol.requests(id).first?.headers["Authorization"] == "Bearer jan-local-key")
    }

    @Test func completionSendsChosenModelAndParsesAnswer() async throws {
        let (provider, id) = try jan { _ in .ok(AIFixtures.chatCompletion(content: "Priya needs sign-off by Friday.")) }
        let completion = try await provider.complete(request, modelID: "Qwen3-4B-Instruct-2507-Q4_K_M")
        #expect(completion.text == "Priya needs sign-off by Friday.")
        #expect(completion.providerKind == .jan)
        #expect(completion.modelID == "Qwen3-4B-Instruct-2507-Q4_K_M")
        #expect(completion.locality == .onDevice)
        #expect(completion.finishReason == .stop)
        #expect(completion.promptTokens == 412)

        let sent = try #require(StubURLProtocol.requests(id).first)
        #expect(sent.method == "POST")
        #expect(sent.path == "/v1/chat/completions")
        let body = sent.json
        #expect(body["model"] as? String == "Qwen3-4B-Instruct-2507-Q4_K_M")
        #expect(body["stream"] as? Bool == false)
        #expect(body["max_tokens"] as? Int == 300)
        #expect(body["response_format"] == nil)
        #expect(body["provider"] == nil)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])
        #expect(messages[1]["content"] == "Summarise M1.")
    }

    @Test func lengthFinishIsReported() async throws {
        let (provider, _) = try jan { _ in .ok(AIFixtures.chatCompletion(content: "Priya needs", finish: "length")) }
        #expect(try await provider.complete(request, modelID: "m").finishReason == .length)
    }

    @Test func reasoningBlocksAreRemoved() async throws {
        let (provider, _) = try jan { _ in .ok(AIFixtures.chatCompletion(content: "<think>\nThe user wants…\n</think>\n\nReady")) }
        #expect(try await provider.complete(request, modelID: "m").text == "Ready")
    }

    @Test func jsonRequestsSendSchemaAndInstructions() async throws {
        let schema = JSONSchema.object(properties: [.init("summary", .string()), .init("source", .messageReference())])
        let jsonRequest = AICompletionRequest(system: "Base.", prompt: "P", responseFormat: .json(name: "summary", schema: schema),
                                              manifest: .noEmailContent)
        let (provider, id) = try jan { _ in .ok(AIFixtures.chatCompletion(content: #"{"summary":"x","source":"M1"}"#)) }
        _ = try await provider.complete(jsonRequest, modelID: "m")
        let body = try #require(StubURLProtocol.requests(id).first).json
        let format = try #require(body["response_format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let jsonSchema = try #require(format["json_schema"] as? [String: Any])
        #expect(jsonSchema["name"] as? String == "summary")
        #expect(jsonSchema["strict"] as? Bool == true)
        let system = try #require((body["messages"] as? [[String: String]])?.first?["content"])
        #expect(system.hasPrefix("Base."))
        #expect(system.contains(#""additionalProperties":false"#))
    }

    @Test func retriesOnceWithoutResponseFormatWhenServerRejectsIt() async throws {
        let schema = JSONSchema.object(properties: [.init("ok", .boolean())])
        let jsonRequest = AICompletionRequest(system: "S", prompt: "P", responseFormat: .json(name: "check", schema: schema),
                                              manifest: .noEmailContent)
        let (provider, id) = try jan { sent in
            sent.json["response_format"] != nil
                ? .http(status: 400, json: #"{"error":{"message":"'response_format' of type 'json_schema' is not supported"}}"#)
                : .ok(AIFixtures.chatCompletion(content: #"{"ok":true}"#))
        }
        let completion = try await provider.complete(jsonRequest, modelID: "the-model")
        #expect(completion.text == #"{"ok":true}"#)
        let sent = StubURLProtocol.requests(id)
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0.json["model"] as? String == "the-model" })
    }

    // MARK: Error mapping

    @Test func connectionRefusedMeansServerNotRunning() async throws {
        let (provider, _) = try jan { _ in .failure(.cannotConnectToHost) }
        await expectError(.serverNotRunning(provider: .jan, endpoint: "http://127.0.0.1:1337/v1")) { () throws(AIProviderError) in
            _ = try await provider.listModels()
        }
        let availability = await provider.availability()
        #expect(availability == .unavailable(.serverNotRunning(provider: .jan, endpoint: "http://127.0.0.1:1337/v1")))
        #expect(AIProviderError.serverNotRunning(provider: .jan, endpoint: "x").errorDescription?.contains("Local API Server") == true)
    }

    @Test func timeoutIsTyped() async throws {
        let (provider, _) = try jan { _ in .failure(.timedOut) }
        await expectError(.timeout(provider: .jan)) { () throws(AIProviderError) in _ = try await provider.complete(request, modelID: "m") }
    }

    @Test func unauthorisedIsAuthenticationFailure() async throws {
        let (provider, _) = try jan { _ in .http(status: 401, json: #"{"message":"Invalid API key"}"#) }
        await expectError(.authenticationFailed(provider: .jan, detail: "Invalid API key")) { () throws(AIProviderError) in
            _ = try await provider.listModels()
        }
    }

    @Test func unknownModelIsModelNotFound() async throws {
        let (session, _) = StubURLProtocol.session { _ in .http(status: 404, json: AIFixtures.ollamaModelNotFound) }
        let provider = try LocalHTTPProvider(kind: .ollama, baseURL: nil, apiKey: nil, session: session)
        await expectError(.modelNotFound(provider: .ollama, model: "mistral:7b")) { () throws(AIProviderError) in
            _ = try await provider.complete(request, modelID: "mistral:7b")
        }
    }

    @Test func janUnknownModelIsModelNotFound() async throws {
        let (provider, _) = try jan { _ in .http(status: 400, json: AIFixtures.janUnknownModel) }
        await expectError(.modelNotFound(provider: .jan, model: "no-such-model")) { () throws(AIProviderError) in
            _ = try await provider.complete(request, modelID: "no-such-model")
        }
    }

    @Test func unloadedModelIsModelNotLoaded() async throws {
        let (session, _) = StubURLProtocol.session { _ in .http(status: 400, json: AIFixtures.lmStudioNoModelsLoaded) }
        let provider = try LocalHTTPProvider(kind: .lmStudio, baseURL: nil, apiKey: nil, session: session)
        do {
            _ = try await provider.complete(request, modelID: "qwen2.5-7b-instruct")
            Issue.record("Expected modelNotLoaded")
        } catch {
            guard case .modelNotLoaded(.lmStudio, "qwen2.5-7b-instruct", let detail) = error else {
                Issue.record("Unexpected \(error)")
                return
            }
            #expect(detail?.contains("No models loaded") == true)
        }
    }

    @Test func rateLimitCarriesRetryAfter() async throws {
        let (provider, _) = try jan { _ in .http(status: 429, json: #"{"error":{"message":"slow down"}}"#, headers: ["Retry-After": "30"]) }
        await expectError(.rateLimited(provider: .jan, retryAfter: 30)) { () throws(AIProviderError) in _ = try await provider.complete(request, modelID: "m") }
    }

    @Test func contextOverflowIsRecognised() async throws {
        let body = #"{"error":{"code":400,"message":"the request exceeds the available context size, try increasing it","type":"exceed_context_size_error"}}"#
        let (provider, _) = try jan { _ in .http(status: 400, json: body) }
        await expectError(.contextTooLong(provider: .jan)) { () throws(AIProviderError) in _ = try await provider.complete(request, modelID: "m") }
    }

    @Test func serverErrorKeepsStatusAndDetail() async throws {
        let (provider, _) = try jan { _ in .http(status: 500, json: #"{"error":{"message":"llama runner crashed"}}"#) }
        await expectError(.server(provider: .jan, status: 500, detail: "llama runner crashed")) { () throws(AIProviderError) in
            _ = try await provider.complete(request, modelID: "m")
        }
    }

    @Test func wrongEndpointIsEndpointNotFound() async throws {
        let (provider, _) = try jan { _ in .http(status: 404, json: "Cannot GET /v1/models") }
        await expectError(.endpointNotFound(provider: .jan, endpoint: "http://127.0.0.1:1337/v1")) { () throws(AIProviderError) in
            _ = try await provider.listModels()
        }
    }

    @Test func unreadableResponsesAreInvalid() async throws {
        let (provider, _) = try jan { _ in .ok(#"{"unexpected":true}"#) }
        do {
            _ = try await provider.complete(request, modelID: "m")
            Issue.record("Expected invalidResponse")
        } catch {
            guard case .invalidResponse(.jan, _) = error else { Issue.record("Unexpected \(error)"); return }
        }
        let (empty, _) = try jan { _ in .ok(#"{"choices":[]}"#) }
        do {
            _ = try await empty.complete(request, modelID: "m")
            Issue.record("Expected invalidResponse")
        } catch {
            guard case .invalidResponse(.jan, _) = error else { Issue.record("Unexpected \(error)"); return }
        }
    }

    @Test func errorReportedInsideSuccessfulStatusIsNotTreatedAsAnswer() async throws {
        let (provider, _) = try jan { _ in .ok(#"{"error":{"message":"model not loaded"}}"#) }
        do {
            _ = try await provider.complete(request, modelID: "m")
            Issue.record("Expected modelNotLoaded")
        } catch {
            guard case .modelNotLoaded(.jan, "m", _) = error else { Issue.record("Unexpected \(error)"); return }
        }
    }

    @Test func retryAfterAcceptsHTTPDate() {
        let date = Date().addingTimeInterval(120)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let response = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 429, httpVersion: nil,
                                       headerFields: ["Retry-After": formatter.string(from: date)])!
        let seconds = try! #require(OpenAICompatibleClient.retryAfter(response))
        #expect(seconds > 100 && seconds <= 120)
    }
}

@Suite("Runtime-specific model listing")
struct ModelListingTests {
    @Test func ollamaUsesNativeTagsAndReportsLoadedModels() async throws {
        let (session, id) = StubURLProtocol.session { sent in
            switch sent.path {
            case "/api/tags": .ok(AIFixtures.ollamaTags)
            case "/api/ps": .ok(AIFixtures.ollamaPS)
            default: .http(status: 404, json: "{}")
            }
        }
        let provider = try LocalHTTPProvider(kind: .ollama, baseURL: nil, apiKey: nil, session: session)
        let models = try await provider.listModels()
        #expect(models.map(\.id) == ["llama3.2:3b", "qwen3:8b"])  // The embedding model is left out.
        #expect(models.map(\.loadState) == [.loaded, .notLoaded])
        #expect(StubURLProtocol.requests(id).map(\.url.absoluteString) == [
            "http://127.0.0.1:11434/api/tags", "http://127.0.0.1:11434/api/ps",
        ])
    }

    @Test func ollamaLoadStateIsBestEffort() async throws {
        let (session, _) = StubURLProtocol.session { sent in
            sent.path == "/api/tags" ? .ok(AIFixtures.ollamaTags) : .failure(.timedOut)
        }
        let provider = try LocalHTTPProvider(kind: .ollama, baseURL: nil, apiKey: nil, session: session)
        #expect(try await provider.listModels().map(\.loadState) == [.notLoaded, .notLoaded])
    }

    @Test func lmStudioReportsStateAndContextAndSkipsEmbeddings() async throws {
        let (session, id) = StubURLProtocol.session { _ in .ok(AIFixtures.lmStudioModels) }
        let provider = try LocalHTTPProvider(kind: .lmStudio, baseURL: nil, apiKey: nil, session: session)
        let models = try await provider.listModels()
        #expect(models.map(\.id) == ["qwen2.5-7b-instruct", "gemma-3-4b-it"])
        #expect(models.map(\.loadState) == [.loaded, .notLoaded])
        #expect(models.first?.contextLength == 32768)
        #expect(StubURLProtocol.requests(id).first?.url.absoluteString == "http://127.0.0.1:1234/api/v0/models")
    }

    @Test func lmStudioFallsBackToStandardListing() async throws {
        let (session, id) = StubURLProtocol.session { sent in
            sent.path == "/v1/models" ? .ok(AIFixtures.janModels) : .http(status: 404, json: #"{"error":"Unexpected endpoint"}"#)
        }
        let provider = try LocalHTTPProvider(kind: .lmStudio, baseURL: "http://localhost:1234/v1", apiKey: nil, session: session)
        #expect(try await provider.listModels().count == 2)
        #expect(StubURLProtocol.requests(id).map(\.path) == ["/api/v0/models", "/v1/models"])
    }
}

@Suite("Local endpoints")
struct LocalEndpointTests {
    @Test(arguments: ["http://127.0.0.1:1337/v1", "http://localhost:11434/v1/", "http://[::1]:1234/v1", "https://127.0.0.2:8443/v1",
                      " http://LOCALHOST:1337/v1 "])
    func acceptsLoopback(_ text: String) throws {
        let url = try LocalEndpoint.validate(text, provider: .jan)
        #expect(!url.absoluteString.hasSuffix("/"))
    }

    @Test(arguments: ["http://192.168.1.20:11434/v1", "http://my-mac.local:1337/v1", "https://api.example.com/v1", "http://127.0.0.1.example.com/v1",
                      "http://10.0.0.1/v1"])
    func rejectsHostsOffThisMac(_ text: String) {
        #expect(throws: AIProviderError.self) { try LocalEndpoint.validate(text, provider: .ollama) }
        do {
            _ = try LocalEndpoint.validate(text, provider: .ollama)
        } catch {
            guard case .endpointNotLocal = error else { Issue.record("Unexpected \(error)"); return }
        }
    }

    @Test(arguments: ["", "127.0.0.1:1337", "ftp://127.0.0.1/v1", "http://127.0.0.1:1337/v1?x=1", "http://user@127.0.0.1/v1"])
    func rejectsMalformedAddresses(_ text: String) {
        do {
            _ = try LocalEndpoint.validate(text, provider: .jan)
            Issue.record("Accepted \(text)")
        } catch {
            guard case .invalidEndpoint = error else { Issue.record("Unexpected \(error)"); return }
        }
    }

    @Test func providerRefusesRemoteOverride() {
        let (session, _) = StubURLProtocol.session { _ in .ok("{}") }
        #expect(throws: AIProviderError.endpointNotLocal(provider: .jan, endpoint: "http://192.168.1.20:1337/v1")) {
            try LocalHTTPProvider(kind: .jan, baseURL: "http://192.168.1.20:1337/v1", apiKey: nil, session: session)
        }
    }
}

@Suite("OpenRouter")
struct OpenRouterTests {
    @Test func missingKeyNeverTouchesTheNetwork() async {
        let (session, id) = StubURLProtocol.session { _ in .ok("{}") }
        let provider = OpenRouterProvider(apiKey: "  ", requiresZeroDataRetention: false, session: session)
        #expect(await provider.availability() == .unavailable(.missingAPIKey(provider: .openRouter)))
        await expectError(.missingAPIKey(provider: .openRouter)) { () throws(AIProviderError) in
            _ = try await provider.complete(request, modelID: "openai/gpt-4o-mini")
        }
        #expect(StubURLProtocol.requests(id).isEmpty)
    }

    @Test func availabilityChecksTheKey() async {
        let (session, id) = StubURLProtocol.session { sent in
            sent.headers["Authorization"] == "Bearer sk-or-good" ? .ok(AIFixtures.openRouterKey) : .http(status: 401, json: AIFixtures.openRouterInvalidKey)
        }
        #expect(await OpenRouterProvider(apiKey: "sk-or-good", requiresZeroDataRetention: false, session: session).availability() == .available)
        let bad = await OpenRouterProvider(apiKey: "sk-or-bad", requiresZeroDataRetention: false, session: session).availability()
        #expect(bad == .unavailable(.authenticationFailed(provider: .openRouter, detail: "No auth credentials found")))
        #expect(StubURLProtocol.requests(id).first?.url.absoluteString == "https://openrouter.ai/api/v1/key")
    }

    @Test func listsModelsSortedByName() async throws {
        let (session, _) = StubURLProtocol.session { _ in .ok(AIFixtures.openRouterModels) }
        let models = try await OpenRouterProvider(apiKey: nil, requiresZeroDataRetention: false, session: session).listModels()
        #expect(models.map(\.displayName) == ["Anthropic: Claude Haiku 4.5", "OpenAI: GPT-4o-mini"])
        #expect(models.last?.contextLength == 128000)
    }

    @Test func completionsAlwaysDenyDataCollection() async throws {
        let (session, id) = StubURLProtocol.session { _ in .ok(AIFixtures.chatCompletion(content: "Done", model: "openai/gpt-4o-mini")) }
        let provider = OpenRouterProvider(apiKey: "sk-or-good", requiresZeroDataRetention: false, session: session)
        let completion = try await provider.complete(request, modelID: "openai/gpt-4o-mini")
        #expect(completion.locality == .cloud)
        let body = try #require(StubURLProtocol.requests(id).first).json
        let preferences = try #require(body["provider"] as? [String: Any])
        #expect(preferences["data_collection"] as? String == "deny")
        #expect(preferences["zdr"] == nil)
        #expect(body["models"] == nil)  // Never a list of fallback models.
    }

    @Test func zeroDataRetentionIsRequestedWhenRequired() async throws {
        let (session, id) = StubURLProtocol.session { _ in .ok(AIFixtures.chatCompletion(content: "Done")) }
        _ = try await OpenRouterProvider(apiKey: "k", requiresZeroDataRetention: true, session: session).complete(request, modelID: "a/b")
        let preferences = try #require(StubURLProtocol.requests(id).first?.json["provider"] as? [String: Any])
        #expect(preferences["zdr"] as? Bool == true)
    }

    @Test func cloudErrorsAreMapped() async {
        let cases: [(String, Int, AIProviderError)] = [
            (AIFixtures.openRouterNoCredits, 402, .insufficientCredits(provider: .openRouter)),
            (AIFixtures.openRouterDataPolicy, 404, .noEndpointMatchesDataPolicy(provider: .openRouter, model: "openai/gpt-4o-mini")),
        ]
        for (body, status, expected) in cases {
            let (session, _) = StubURLProtocol.session { _ in .http(status: status, json: body) }
            let provider = OpenRouterProvider(apiKey: "k", requiresZeroDataRetention: false, session: session)
            await expectError(expected) { () throws(AIProviderError) in _ = try await provider.complete(request, modelID: "openai/gpt-4o-mini") }
        }
        let (offline, _) = StubURLProtocol.session { _ in .failure(.notConnectedToInternet) }
        await expectError(.offline) { () throws(AIProviderError) in
            _ = try await OpenRouterProvider(apiKey: "k", requiresZeroDataRetention: false, session: offline).complete(request, modelID: "a/b")
        }
    }

    @Test func privacyInformationCombinesEndpointsZDRAndProviderPolicies() async throws {
        let (session, id) = StubURLProtocol.session { sent in
            switch sent.path {
            case "/api/v1/models/openai/gpt-4o-mini/endpoints": .ok(AIFixtures.openRouterEndpoints)
            case "/api/v1/endpoints/zdr": .ok(AIFixtures.openRouterZDR)
            case "/api/v1/providers": .ok(AIFixtures.openRouterProviders)
            default: .http(status: 404, json: "{}")
            }
        }
        let provider = OpenRouterProvider(apiKey: nil, requiresZeroDataRetention: false, session: session)
        let info = try await provider.privacyInformation(modelID: "openai/gpt-4o-mini")
        #expect(info.modelName == "OpenAI: GPT-4o-mini")
        #expect(info.endpoints.map(\.providerName) == ["Azure", "OpenAI"])
        #expect(info.endpoints.map(\.isZeroDataRetention) == [true, false])
        #expect(info.endpoints.first?.privacyPolicyURL?.host() == "www.microsoft.com")
        #expect(info.endpoints.first?.datacenters == ["US", "SE"])
        #expect(info.hasZeroDataRetentionEndpoint)
        #expect(StubURLProtocol.requests(id).allSatisfy { $0.headers["Authorization"] == nil })
    }
}

@Suite("Apple Foundation Models")
struct FoundationModelsProviderTests {
    @Test func reportsAvailabilityWithoutCrashing() async throws {
        let provider = AppleFoundationModelsProvider()
        switch await provider.availability() {
        case .available:
            #expect(try await provider.listModels().map(\.id) == [AppleFoundationModelsProvider.modelID])
        case .unavailable(let error):
            guard case .unsupportedOnThisMac(.appleFoundationModels, let reason) = error else {
                Issue.record("Unexpected \(error)")
                return
            }
            #expect(!reason.isEmpty)
        }
    }

    @Test func rejectsOtherModelIDs() async {
        await expectError(.modelNotFound(provider: .appleFoundationModels, model: "gpt-4")) { () throws(AIProviderError) in
            _ = try await AppleFoundationModelsProvider().complete(request, modelID: "gpt-4")
        }
    }
}
