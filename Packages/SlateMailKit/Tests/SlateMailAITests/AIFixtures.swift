import Foundation
@testable import SlateMailAI

/// Response bodies modelled on what each runtime actually returns. Tests only.
enum AIFixtures {
    /// Jan (OpenAI-compatible `/v1/models`). Shape and the embedding entry as returned by Jan's Local API Server.
    static let janModels = """
    {"object":"list","data":[
      {"id":"Qwen3-4B-Instruct-2507-Q4_K_M","object":"model","created":1,"owned_by":"llama.cpp"},
      {"id":"Llama-3.2-3B-Instruct-Q8_0","object":"model","created":1,"owned_by":"llama.cpp"},
      {"id":"sentence-transformer-mini","object":"model","created":1,"owned_by":"llama.cpp"}
    ]}
    """
    static let janUnknownModel = #"{"error":{"code":400,"message":"unknown engine route: no-such-model"}}"#

    static func chatCompletion(content: String, finish: String = "stop", model: String = "Qwen3-4B-Instruct-2507-Q4_K_M") -> String {
        let encoded = String(decoding: try! JSONEncoder().encode(content), as: UTF8.self)
        return """
        {"id":"chatcmpl-123","object":"chat.completion","created":1764590000,"model":"\(model)",
         "choices":[{"index":0,"message":{"role":"assistant","content":\(encoded)},"finish_reason":"\(finish)"}],
         "usage":{"prompt_tokens":412,"completion_tokens":37,"total_tokens":449}}
        """
    }

    /// Ollama native endpoints.
    static let ollamaTags = """
    {"models":[
      {"name":"llama3.2:3b","model":"llama3.2:3b","size":2019393189,"details":{"format":"gguf","family":"llama","parameter_size":"3.2B","quantization_level":"Q4_K_M"}},
      {"name":"qwen3:8b","model":"qwen3:8b","size":5225388164,"details":{"format":"gguf","family":"qwen3","parameter_size":"8.2B","quantization_level":"Q4_K_M"}},
      {"name":"nomic-embed-text:latest","model":"nomic-embed-text:latest","size":274302450,"details":{"format":"gguf","family":"nomic-bert","parameter_size":"137M","quantization_level":"F16"}}
    ]}
    """
    static let ollamaPS = """
    {"models":[{"name":"llama3.2:3b","model":"llama3.2:3b","size":3400000000,"expires_at":"2026-12-01T10:05:00Z"}]}
    """
    static let ollamaModelNotFound = #"{"error":{"message":"model \"mistral:7b\" not found, try pulling it first","type":"api_error","param":null,"code":null}}"#

    /// LM Studio REST API (`/api/v0/models`).
    static let lmStudioModels = """
    {"object":"list","data":[
      {"id":"qwen2.5-7b-instruct","object":"model","type":"llm","publisher":"lmstudio-community","arch":"qwen2","compatibility_type":"gguf","quantization":"Q4_K_M","state":"loaded","max_context_length":32768},
      {"id":"gemma-3-4b-it","object":"model","type":"vlm","publisher":"lmstudio-community","arch":"gemma3","compatibility_type":"gguf","quantization":"Q4_K_M","state":"not-loaded","max_context_length":131072},
      {"id":"text-embedding-nomic-embed-text-v1.5","object":"model","type":"embeddings","publisher":"nomic-ai","arch":"nomic-bert","compatibility_type":"gguf","quantization":"Q4_K_M","state":"not-loaded","max_context_length":2048}
    ]}
    """
    static let lmStudioNoModelsLoaded = #"{"error":"No models loaded. Please load a model in the developer page or use the `lms load` command."}"#

    /// OpenRouter.
    static let openRouterModels = """
    {"data":[
      {"id":"openai/gpt-4o-mini","name":"OpenAI: GPT-4o-mini","context_length":128000,"pricing":{"prompt":"0.00000015","completion":"0.0000006"}},
      {"id":"anthropic/claude-haiku-4.5","name":"Anthropic: Claude Haiku 4.5","context_length":200000,"pricing":{"prompt":"0.000001","completion":"0.000005"}}
    ]}
    """
    static let openRouterKey = #"{"data":{"label":"sk-or-v1-abc...xyz","limit":null,"usage":0.0123,"is_free_tier":false}}"#
    static let openRouterInvalidKey = #"{"error":{"message":"No auth credentials found","code":401}}"#
    static let openRouterNoCredits = #"{"error":{"message":"Insufficient credits. Add more using https://openrouter.ai/credits","code":402}}"#
    static let openRouterDataPolicy = #"{"error":{"message":"No endpoints found matching your data policy (Paid model training). Configure: https://openrouter.ai/settings/privacy","code":404}}"#
    static let openRouterEndpoints = """
    {"data":{"id":"openai/gpt-4o-mini","name":"OpenAI: GPT-4o-mini","created":1721260800,"endpoints":[
      {"name":"Azure | openai/gpt-4o-mini","model_id":"openai/gpt-4o-mini","provider_name":"Azure","tag":"azure","context_length":128000},
      {"name":"OpenAI | openai/gpt-4o-mini","model_id":"openai/gpt-4o-mini","provider_name":"OpenAI","tag":"openai","context_length":128000}
    ]}}
    """
    static let openRouterZDR = """
    {"data":[
      {"name":"Azure | openai/gpt-4o-mini-2024-07-18","model_id":"openai/gpt-4o-mini","provider_name":"Azure","tag":"azure"},
      {"name":"Liquid | liquid/d1.3-ultra-20261130","model_id":"liquid/d1.3-ultra","provider_name":"Liquid","tag":"liquid"}
    ]}
    """
    static let openRouterProviders = """
    {"data":[
      {"name":"Azure","slug":"azure","privacy_policy_url":"https://www.microsoft.com/en-us/privacy/privacystatement","terms_of_service_url":"https://www.microsoft.com/en-us/legal/terms-of-use","status_page_url":null,"headquarters":"US","datacenters":["US","SE"]},
      {"name":"OpenAI","slug":"openai","privacy_policy_url":"https://openai.com/policies/privacy-policy/","terms_of_service_url":"https://openai.com/policies/row-terms-of-use/","status_page_url":null,"headquarters":"US","datacenters":[]}
    ]}
    """
}

extension StubURLProtocol.Request {
    /// The JSON request body as a dictionary.
    var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]  // Tests: absent body reads as empty.
    }
}
