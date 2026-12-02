import Foundation
import Testing
import SlateMailDomain
import SlateMailPersistence
@testable import SlateMailAI

/// A provider that records calls and answers (or fails) as told.
private final class FakeProvider: AIProvider, @unchecked Sendable {
    let kind: AIProviderKind
    private let lock = NSLock()
    private var _calls: [String] = []
    var failure: AIProviderError?

    init(kind: AIProviderKind, failure: AIProviderError? = nil) {
        self.kind = kind
        self.failure = failure
    }

    var calls: [String] { lock.withLock { _calls } }

    func availability() async -> AIAvailability { .available }
    func listModels() async throws(AIProviderError) -> [AIModelInfo] { [] }
    func complete(_ request: AICompletionRequest, modelID: String) async throws(AIProviderError) -> AICompletion {
        lock.withLock { _calls.append(modelID) }
        if let failure { throw failure }
        return AICompletion(text: "answer from \(kind.rawValue)", providerKind: kind, modelID: modelID, finishReason: .stop)
    }
}

private struct FakeFactory: AIProviderMaking {
    let providers: [AIProviderKind: FakeProvider]
    var cloudKeyPresent = true

    func makeProvider(for config: AIProviderConfigRecord) throws(AIProviderError) -> any AIProvider {
        guard let provider = providers[config.kind] else { throw .missingAPIKey(provider: config.kind) }
        return provider
    }

    func hasRequiredCredentials(for kind: AIProviderKind) -> Bool { kind != .openRouter || cloudKeyPresent }
}

private final class PolicyBox: @unchecked Sendable {
    var value: CloudFallbackPolicy
    init(_ value: CloudFallbackPolicy) { self.value = value }
}

private struct Setup {
    let store: AIProviderConfigStore
    let jan = FakeProvider(kind: .jan)
    let cloud = FakeProvider(kind: .openRouter)
    let policy: PolicyBox
    var cloudKeyPresent = true

    init(policy: CloudFallbackPolicy = .never) throws {
        store = AIProviderConfigStore(database: try AppDatabase.inMemory())
        self.policy = PolicyBox(policy)
    }

    var router: AIRouter {
        let policy = self.policy
        return AIRouter(configs: store, factory: FakeFactory(providers: [.jan: jan, .openRouter: cloud], cloudKeyPresent: cloudKeyPresent),
                        fallbackPolicy: { policy.value })
    }

    func selectJan(model: String? = "qwen3-4b") throws {
        try store.save(AIProviderConfigRecord(kind: .jan, modelID: model))
        try store.select(.jan)
    }

    func configureCloud(model: String = "openai/gpt-4o-mini", consent: Bool = true, version: Int = CloudDisclosure.currentVersion) throws {
        try store.save(AIProviderConfigRecord(kind: .openRouter, modelID: model))
        if consent { try store.recordCloudConsent(kind: .openRouter, modelID: model, version: version) }
    }
}

private let emailRequest = AICompletionRequest(
    system: "S", prompt: "P",
    manifest: AIContentManifest(messageIDs: ["acct:m1", "acct:m2"], fields: ["sender", "subject", "body text"],
                                characterCount: 1_800, estimatedTokens: 520))

@Suite("AI router")
struct AIRouterTests {
    @Test func failsWithoutSelection() async throws {
        let setup = try Setup()
        await #expect(throws: AIRouterError.noProviderSelected) { _ = try await setup.router.complete(emailRequest) }
    }

    @Test func failsWithoutModel() async throws {
        let setup = try Setup()
        try setup.selectJan(model: nil)
        await #expect(throws: AIRouterError.noModelSelected(.jan)) { _ = try await setup.router.complete(emailRequest) }
    }

    @Test func usesExactlyTheSelectedProviderAndModel() async throws {
        let setup = try Setup()
        try setup.configureCloud()
        try setup.selectJan()
        let completion = try await setup.router.complete(emailRequest)
        #expect(completion.providerKind == .jan)
        #expect(completion.modelID == "qwen3-4b")
        #expect(setup.jan.calls == ["qwen3-4b"])
        #expect(setup.cloud.calls.isEmpty)
    }

    @Test func localFailureNeverFallsBackSilently() async throws {
        let setup = try Setup(policy: .never)
        setup.jan.failure = .serverNotRunning(provider: .jan, endpoint: "http://127.0.0.1:1337/v1")
        try setup.configureCloud()
        try setup.selectJan()
        await #expect(throws: AIRouterError.providerFailed(setup.jan.failure!, cloudOffer: nil)) {
            _ = try await setup.router.complete(emailRequest)
        }
        #expect(setup.cloud.calls.isEmpty)
    }

    @Test func localFailureOffersCloudOnlyWhenAllowedAndConsented() async throws {
        let setup = try Setup(policy: .askEachTime)
        setup.jan.failure = .modelNotLoaded(provider: .jan, model: "qwen3-4b", detail: nil)
        try setup.configureCloud()
        try setup.selectJan()

        do {
            _ = try await setup.router.complete(emailRequest)
            Issue.record("Expected failure")
        } catch {
            guard case .providerFailed(_, let offer?) = error else { Issue.record("Expected an offer, got \(error)"); return }
            #expect(offer.requestID == emailRequest.id)
            #expect(offer.disclosure.modelID == "openai/gpt-4o-mini")
            #expect(offer.disclosure.manifest == emailRequest.manifest)
            #expect(offer.disclosure.paragraphs.first?.contains("2 emails") == true)
            #expect(offer.disclosure.paragraphs.joined().contains("data_collection: deny"))
            // An offer alone sends nothing.
            #expect(setup.cloud.calls.isEmpty)

            let completion = try await setup.router.complete(emailRequest, cloudGrant: offer.grantConsent())
            #expect(completion.providerKind == .openRouter)
            #expect(setup.cloud.calls == ["openai/gpt-4o-mini"])
        }
        // The grant isn't remembered: the next request fails locally again and offers again.
        let next = AICompletionRequest(system: "S", prompt: "P", manifest: emailRequest.manifest)
        do {
            _ = try await setup.router.complete(next)
        } catch {
            guard case .providerFailed(_, .some) = error else { Issue.record("Unexpected \(error)"); return }
        }
        #expect(setup.cloud.calls.count == 1)
    }

    @Test func noOfferWithoutCloudConsentOrKey() async throws {
        let unconsented = try Setup(policy: .askEachTime)
        unconsented.jan.failure = .timeout(provider: .jan)
        try unconsented.configureCloud(consent: false)
        try unconsented.selectJan()
        await #expect(throws: AIRouterError.providerFailed(.timeout(provider: .jan), cloudOffer: nil)) {
            _ = try await unconsented.router.complete(emailRequest)
        }

        var keyless = try Setup(policy: .askEachTime)
        keyless.cloudKeyPresent = false
        keyless.jan.failure = .timeout(provider: .jan)
        try keyless.configureCloud()
        try keyless.selectJan()
        await #expect(throws: AIRouterError.providerFailed(.timeout(provider: .jan), cloudOffer: nil)) {
            _ = try await keyless.router.complete(emailRequest)
        }
    }

    @Test func requestProblemsNeverOfferCloud() async throws {
        let setup = try Setup(policy: .askEachTime)
        setup.jan.failure = .cancelled
        try setup.configureCloud()
        try setup.selectJan()
        await #expect(throws: AIRouterError.providerFailed(.cancelled, cloudOffer: nil)) { _ = try await setup.router.complete(emailRequest) }
    }

    @Test func grantsAreBoundToTheirRequestAndCurrentSettings() async throws {
        let setup = try Setup(policy: .askEachTime)
        setup.jan.failure = .timeout(provider: .jan)
        try setup.configureCloud()
        try setup.selectJan()
        var offer: CloudOffer?
        do { _ = try await setup.router.complete(emailRequest) } catch { if case .providerFailed(_, let made) = error { offer = made } }
        let grant = try #require(offer).grantConsent()

        let other = AICompletionRequest(system: "S", prompt: "different", manifest: emailRequest.manifest)
        await #expect(throws: AIRouterError.cloudOfferNoLongerValid) { _ = try await setup.router.complete(other, cloudGrant: grant) }

        setup.policy.value = .never
        await #expect(throws: AIRouterError.cloudOfferNoLongerValid) { _ = try await setup.router.complete(emailRequest, cloudGrant: grant) }

        setup.policy.value = .askEachTime
        try setup.configureCloud(model: "anthropic/claude-haiku-4.5")
        await #expect(throws: AIRouterError.cloudOfferNoLongerValid) { _ = try await setup.router.complete(emailRequest, cloudGrant: grant) }
        #expect(setup.cloud.calls.isEmpty)
    }

    @Test func cloudNeedsConsentForTheCurrentModelAndDisclosure() async throws {
        let setup = try Setup()
        try setup.configureCloud(consent: false)
        try setup.store.select(.openRouter)
        await #expect(throws: AIRouterError.cloudConsentRequired(CloudDisclosure(
            providerKind: .openRouter, modelID: "openai/gpt-4o-mini", requiresZeroDataRetention: false))) {
            _ = try await setup.router.complete(emailRequest)
        }

        // Consent given for another model doesn't carry over.
        try setup.store.recordCloudConsent(kind: .openRouter, modelID: "anthropic/claude-haiku-4.5", version: CloudDisclosure.currentVersion)
        await #expect(throws: AIRouterError.self) { _ = try await setup.router.complete(emailRequest) }

        // Nor does consent to an older disclosure.
        try setup.store.recordCloudConsent(kind: .openRouter, modelID: "openai/gpt-4o-mini", version: CloudDisclosure.currentVersion - 1)
        await #expect(throws: AIRouterError.self) { _ = try await setup.router.complete(emailRequest) }
        #expect(setup.cloud.calls.isEmpty)

        try setup.store.recordCloudConsent(kind: .openRouter, modelID: "openai/gpt-4o-mini", version: CloudDisclosure.currentVersion)
        #expect(try await setup.router.complete(emailRequest).providerKind == .openRouter)
    }

    @Test func cloudFailureNeverOffersAnything() async throws {
        let setup = try Setup(policy: .askEachTime)
        setup.cloud.failure = .rateLimited(provider: .openRouter, retryAfter: 10)
        try setup.configureCloud()
        try setup.store.select(.openRouter)
        await #expect(throws: AIRouterError.providerFailed(.rateLimited(provider: .openRouter, retryAfter: 10), cloudOffer: nil)) {
            _ = try await setup.router.complete(emailRequest)
        }
        #expect(setup.jan.calls.isEmpty)
    }

    @Test func selectionDisclosureDescribesWhatLeavesTheMac() {
        let disclosure = CloudDisclosure(providerKind: .openRouter, modelID: "openai/gpt-4o-mini", requiresZeroDataRetention: true)
        let text = disclosure.paragraphs.joined(separator: " ")
        #expect(text.contains("openai/gpt-4o-mini"))
        #expect(text.contains("body text"))
        #expect(text.contains("zero-data-retention"))
        #expect(text.contains("can't verify"))
        #expect(disclosure.title == "Use OpenRouter for AI?")
    }
}

@Suite("AI provider configuration store")
struct AIProviderConfigStoreTests {
    @Test func savesAndSelectsOneProvider() throws {
        let store = AIProviderConfigStore(database: try AppDatabase.inMemory())
        try store.save(AIProviderConfigRecord(kind: .jan, modelID: "qwen3-4b"))
        try store.save(AIProviderConfigRecord(kind: .ollama, baseURL: "http://localhost:11434/v1", modelID: "llama3.2:3b"))
        #expect(try store.selected() == nil)

        try store.select(.jan)
        #expect(try store.selected()?.kind == .jan)
        try store.select(.ollama)
        #expect(try store.selected()?.kind == .ollama)
        #expect(try store.all().filter(\.isSelected).count == 1)
        #expect(try store.config(for: .ollama)?.effectiveBaseURL?.absoluteString == "http://localhost:11434/v1")
        #expect(try store.config(for: .jan)?.effectiveBaseURL?.absoluteString == "http://127.0.0.1:1337/v1")

        try store.clearSelection()
        #expect(try store.selected() == nil)
    }

    @Test func savingNeverChangesSelection() throws {
        let store = AIProviderConfigStore(database: try AppDatabase.inMemory())
        try store.save(AIProviderConfigRecord(kind: .jan, modelID: "a"))
        try store.select(.jan)
        try store.save(AIProviderConfigRecord(kind: .jan, modelID: "b", isSelected: false))
        #expect(try store.selected()?.modelID == "b")
        try store.save(AIProviderConfigRecord(kind: .lmStudio, modelID: "c", isSelected: true))
        #expect(try store.selected()?.kind == .jan)
    }

    @Test func selectingAnUnconfiguredProviderFails() throws {
        let store = AIProviderConfigStore(database: try AppDatabase.inMemory())
        #expect(throws: AIProviderConfigStoreError.notConfigured(.openRouter)) { try store.select(.openRouter) }
    }

    @Test func consentIsPerModelAndVersionAndRevocationDeselects() throws {
        let store = AIProviderConfigStore(database: try AppDatabase.inMemory())
        try store.save(AIProviderConfigRecord(kind: .openRouter, modelID: "openai/gpt-4o-mini"))
        try store.recordCloudConsent(kind: .openRouter, modelID: "openai/gpt-4o-mini", version: 1)
        try store.select(.openRouter)
        let config = try #require(try store.config(for: .openRouter))
        #expect(config.hasCloudConsent(modelID: "openai/gpt-4o-mini", version: 1))
        #expect(!config.hasCloudConsent(modelID: "openai/gpt-4o", version: 1))
        #expect(!config.hasCloudConsent(modelID: "openai/gpt-4o-mini", version: 2))

        try store.revokeCloudConsent(kind: .openRouter)
        let revoked = try #require(try store.config(for: .openRouter))
        #expect(revoked.cloudConsentAt == nil)
        #expect(!revoked.isSelected)
        #expect(try store.selected() == nil)
    }

    @Test func providerConfigIsNotAIGeneratedData() throws {
        let database = try AppDatabase.inMemory()
        let store = AIProviderConfigStore(database: database)
        try store.save(AIProviderConfigRecord(kind: .jan, modelID: "a"))
        try AIDataStore(database: database).deleteAll()
        #expect(try store.config(for: .jan) != nil)
        #expect(AIProviderConfigRecord.apiKeyAccount(for: .openRouter) == "ai-provider-api-key.v1.openRouter")
    }
}
