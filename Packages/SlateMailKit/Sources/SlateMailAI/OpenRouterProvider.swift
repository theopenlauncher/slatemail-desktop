import Foundation
import SlateMailDomain

/// OpenRouter: a cloud gateway to many models. Email content sent here leaves the Mac, so the router only uses it
/// after consent (see `AIRouter`).
///
/// Every completion asks OpenRouter to route only to endpoints that don't collect data (`data_collection: deny`),
/// and, if the user turned it on, only to zero-data-retention endpoints (`zdr: true`). OpenRouter enforces these;
/// SlateMail can only request them.
public struct OpenRouterProvider: AIProvider {
    public let kind: AIProviderKind = .openRouter
    let client: OpenAICompatibleClient
    let hasAPIKey: Bool
    public let requiresZeroDataRetention: Bool

    public static let baseURL = AIProviderKind.openRouter.defaultBaseURL!  // A constant https URL.

    public init(apiKey: String?, requiresZeroDataRetention: Bool, session: URLSession) {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hasAPIKey = !(key ?? "").isEmpty
        self.requiresZeroDataRetention = requiresZeroDataRetention
        self.client = OpenAICompatibleClient(provider: .openRouter, baseURL: Self.baseURL, apiKey: key, session: session)
    }

    /// The routing preferences sent with every completion.
    public var providerPreferences: OpenAICompatibleClient.ProviderPreferences {
        .init(dataCollection: "deny", zdr: requiresZeroDataRetention ? true : nil)
    }

    /// Checks the API key with `GET /key`, which sends no email content.
    public func availability() async -> AIAvailability {
        guard hasAPIKey else { return .unavailable(.missingAPIKey(provider: kind)) }
        do {
            let _: JSONValue = try await client.get("key")
            return .available
        } catch {
            return .unavailable(error)
        }
    }

    /// The public model list. It needs no key and sends nothing about the user.
    public func listModels() async throws(AIProviderError) -> [AIModelInfo] {
        try await client.listModels()
            .map { AIModelInfo(id: $0.id, displayName: $0.name, contextLength: $0.contextLength) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public func complete(_ request: AICompletionRequest, modelID: String) async throws(AIProviderError) -> AICompletion {
        guard hasAPIKey else { throw .missingAPIKey(provider: kind) }
        return try await ChatCompletionRunner(client: client, providerPreferences: providerPreferences).complete(request, modelID: modelID)
    }

    // MARK: Privacy information

    /// Who can serve a model on OpenRouter, and their published policies. Fetched from OpenRouter's public API;
    /// SlateMail doesn't add claims of its own.
    public func privacyInformation(modelID: String) async throws(AIProviderError) -> OpenRouterPrivacyInformation {
        let path = "models/" + (modelID.split(separator: ":").first.map(String.init) ?? modelID) + "/endpoints"
        let endpoints: EndpointsResponse = try await client.get(path)
        let zdr: ZDRResponse = try await client.get("endpoints/zdr")
        let providers: ProvidersResponse = try await client.get("providers")

        // Matched by provider, since ZDR listings name endpoints by dated model slugs.
        let zdrProviders = Set(zdr.data.filter { $0.modelID == endpoints.data.id }.map { $0.providerName.lowercased() })
        let bySlug = Dictionary(providers.data.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
        let byName = Dictionary(providers.data.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let entries = endpoints.data.endpoints.map { endpoint in
            let slug = endpoint.tag?.split(separator: "/").first.map(String.init)
            let provider = slug.flatMap { bySlug[$0] } ?? byName[endpoint.providerName.lowercased()]
            return OpenRouterPrivacyInformation.Endpoint(
                id: endpoint.tag ?? endpoint.name,
                providerName: endpoint.providerName,
                isZeroDataRetention: zdrProviders.contains(endpoint.providerName.lowercased()),
                privacyPolicyURL: provider?.privacyPolicyURL.flatMap(URL.init(string:)),
                termsOfServiceURL: provider?.termsOfServiceURL.flatMap(URL.init(string:)),
                headquarters: provider?.headquarters,
                datacenters: provider?.datacenters ?? [])
        }
        return OpenRouterPrivacyInformation(modelID: modelID, modelName: endpoints.data.name, endpoints: entries)
    }

    struct EndpointsResponse: Decodable {
        struct Model: Decodable {
            struct Endpoint: Decodable {
                let name: String
                let providerName: String
                let tag: String?
                enum CodingKeys: String, CodingKey {
                    case name, tag
                    case providerName = "provider_name"
                }
            }
            let id: String
            let name: String
            let endpoints: [Endpoint]
        }
        let data: Model
    }

    struct ZDRResponse: Decodable {
        struct Endpoint: Decodable {
            let modelID: String
            let providerName: String
            enum CodingKeys: String, CodingKey {
                case modelID = "model_id"
                case providerName = "provider_name"
            }
        }
        let data: [Endpoint]
    }

    struct ProvidersResponse: Decodable {
        struct Provider: Decodable {
            let name: String
            let slug: String
            let privacyPolicyURL: String?
            let termsOfServiceURL: String?
            let headquarters: String?
            let datacenters: [String]?
            enum CodingKeys: String, CodingKey {
                case name, slug, headquarters, datacenters
                case privacyPolicyURL = "privacy_policy_url"
                case termsOfServiceURL = "terms_of_service_url"
            }
        }
        let data: [Provider]
    }
}

/// What OpenRouter publishes about the endpoints serving one model.
public struct OpenRouterPrivacyInformation: Equatable, Sendable {
    public struct Endpoint: Equatable, Sendable, Identifiable {
        public let id: String
        public let providerName: String
        /// Listed by OpenRouter as a zero-data-retention endpoint.
        public let isZeroDataRetention: Bool
        public let privacyPolicyURL: URL?
        public let termsOfServiceURL: URL?
        public let headquarters: String?
        public let datacenters: [String]
    }

    public let modelID: String
    public let modelName: String
    public let endpoints: [Endpoint]

    public var hasZeroDataRetentionEndpoint: Bool { endpoints.contains(where: \.isZeroDataRetention) }
}
