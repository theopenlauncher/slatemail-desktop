import Foundation
import SlateMailDomain

/// Everything that can go wrong talking to an AI runtime, in terms the user can act on.
///
/// Messages never include prompt or email content. Server messages are kept (they explain the problem) but are
/// shown only in the UI, never logged.
public enum AIProviderError: Error, Equatable, Sendable, LocalizedError {
    /// Nothing is listening at the endpoint (for local runtimes: the app or its server isn't running).
    case serverNotRunning(provider: AIProviderKind, endpoint: String)
    /// The endpoint answered but isn't an OpenAI-compatible API (wrong port or path).
    case endpointNotFound(provider: AIProviderKind, endpoint: String)
    /// The runtime doesn't have the model.
    case modelNotFound(provider: AIProviderKind, model: String)
    /// The runtime has the model but it isn't loaded, and it won't load it on demand.
    case modelNotLoaded(provider: AIProviderKind, model: String, detail: String?)
    case timeout(provider: AIProviderKind)
    case authenticationFailed(provider: AIProviderKind, detail: String?)
    case missingAPIKey(provider: AIProviderKind)
    case rateLimited(provider: AIProviderKind, retryAfter: TimeInterval?)
    /// OpenRouter: the account has no credit left.
    case insufficientCredits(provider: AIProviderKind)
    /// OpenRouter: no endpoint for this model satisfies the data policy SlateMail requires.
    case noEndpointMatchesDataPolicy(provider: AIProviderKind, model: String)
    case contextTooLong(provider: AIProviderKind)
    /// The model refused or its safety system blocked the request.
    case refused(provider: AIProviderKind, detail: String?)
    case offline
    /// A local provider was configured with an endpoint that isn't on this Mac.
    case endpointNotLocal(provider: AIProviderKind, endpoint: String)
    case invalidEndpoint(provider: AIProviderKind, endpoint: String)
    /// The provider can't run on this Mac (OS version, hardware, Apple Intelligence off, model downloading).
    case unsupportedOnThisMac(provider: AIProviderKind, reason: String)
    case server(provider: AIProviderKind, status: Int, detail: String?)
    case invalidResponse(provider: AIProviderKind, detail: String)
    case network(provider: AIProviderKind, detail: String)
    /// The API key couldn't be read from the Keychain.
    case keychain(provider: AIProviderKind, detail: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .serverNotRunning(let provider, let endpoint):
            switch provider {
            case .jan: "Jan isn't responding at \(endpoint). Open Jan and turn on its Local API Server."
            case .ollama: "Ollama isn't responding at \(endpoint). Start the Ollama app, or run “ollama serve”."
            case .lmStudio: "LM Studio isn't responding at \(endpoint). Open LM Studio and start its local server (Developer tab)."
            default: "\(provider.displayName) isn't responding at \(endpoint)."
            }
        case .endpointNotFound(let provider, let endpoint):
            "\(endpoint) answered, but it isn't \(provider.displayName)'s OpenAI-compatible API. Check the port and that the address ends in /v1."
        case .modelNotFound(let provider, let model):
            "\(provider.displayName) doesn't have the model “\(model)”. Choose another model or install it in \(provider.displayName)."
        case .modelNotLoaded(let provider, let model, _):
            "The model “\(model)” isn't loaded in \(provider.displayName). Load or start it in \(provider.displayName), then try again."
        case .timeout(let provider):
            "\(provider.displayName) took too long to answer. Large models on a busy Mac can be slow; try again or choose a smaller model."
        case .authenticationFailed(let provider, _):
            switch provider {
            case .openRouter: "OpenRouter rejected the API key. Check the key in Settings → AI."
            case .jan: "Jan rejected the request. If you set an API key in Jan's Local API Server settings, enter the same key here."
            default: "\(provider.displayName) rejected SlateMail's credentials. Check the API key."
            }
        case .missingAPIKey(let provider):
            "\(provider.displayName) needs an API key. Add it in Settings → AI."
        case .rateLimited(let provider, let retryAfter):
            if let retryAfter, retryAfter > 0 {
                "\(provider.displayName) is limiting requests. Try again in \(Int(retryAfter.rounded(.up))) seconds."
            } else {
                "\(provider.displayName) is limiting requests. Wait a moment and try again."
            }
        case .insufficientCredits(let provider):
            "Your \(provider.displayName) account is out of credit."
        case .noEndpointMatchesDataPolicy(let provider, let model):
            "No \(provider.displayName) endpoint for “\(model)” meets SlateMail's data policy (no data collection, plus zero data retention if you turned it on). Choose another model."
        case .contextTooLong(let provider):
            "The request is longer than the model's context window on \(provider.displayName)."
        case .refused(let provider, _):
            "\(provider.displayName) declined to answer this request."
        case .offline:
            "You're offline."
        case .endpointNotLocal(let provider, let endpoint):
            "\(endpoint) isn't on this Mac. \(provider.displayName) must use 127.0.0.1, localhost or ::1, so that email never leaves your Mac through an on-device provider."
        case .invalidEndpoint(let provider, let endpoint):
            "“\(endpoint)” isn't a valid address for \(provider.displayName). Use the form http://127.0.0.1:PORT/v1."
        case .unsupportedOnThisMac(_, let reason):
            reason
        case .server(let provider, let status, _):
            "\(provider.displayName) reported an error (HTTP \(status))."
        case .invalidResponse(let provider, _):
            "\(provider.displayName) sent a response SlateMail couldn't read."
        case .network(let provider, _):
            "SlateMail couldn't reach \(provider.displayName)."
        case .keychain(let provider, _):
            "SlateMail couldn't read the \(provider.displayName) API key from your Keychain."
        case .cancelled:
            "The request was cancelled."
        }
    }

    /// Extra detail from the server or system, for a "Details" disclosure. Never contains prompt content.
    public var technicalDetail: String? {
        switch self {
        case .modelNotLoaded(_, _, let detail), .authenticationFailed(_, let detail), .refused(_, let detail),
             .server(_, _, let detail):
            detail
        case .invalidResponse(_, let detail), .network(_, let detail), .keychain(_, let detail):
            detail
        default:
            nil
        }
    }

    /// Whether this failure means the runtime itself couldn't be used (as opposed to e.g. a bad request).
    /// Only these failures may lead to an offer of cloud processing.
    public var isRuntimeFailure: Bool {
        switch self {
        case .serverNotRunning, .endpointNotFound, .modelNotFound, .modelNotLoaded, .timeout, .unsupportedOnThisMac,
             .server, .network, .authenticationFailed, .contextTooLong:
            true
        default:
            false
        }
    }
}
