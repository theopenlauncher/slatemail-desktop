import Foundation

/// Why a model's structured answer was rejected. Rejected answers are never shown or stored.
public enum AIOutputError: Error, Equatable, Sendable, LocalizedError {
    /// The answer contained no JSON object.
    case noJSON
    case malformedJSON(String)
    /// The JSON didn't match the schema; each entry names a path and the problem.
    case schemaViolations([String])
    /// The answer cites messages that weren't in its context.
    case unknownMessageReferences([String])
    /// The answer was cut off at the output-token limit.
    case truncated
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .noJSON, .malformedJSON, .decoding: "The model's answer wasn't in the expected format."
        case .schemaViolations: "The model's answer didn't match the expected structure."
        case .unknownMessageReferences: "The model referred to emails that weren't part of the request, so the answer was discarded."
        case .truncated: "The model's answer was cut off before it finished."
        }
    }
}

/// Requests JSON matching a schema and validates the answer, rejecting references to unknown messages.
public enum StructuredOutput {
    /// Instructions appended to the system prompt. Sent to every provider, including those that also enforce
    /// the schema natively, so that runtimes without schema support still know the expected shape.
    public static func instructions(for schema: JSONSchema) -> String {
        """
        Respond with one JSON value only: no prose, no Markdown code fences. It must match this JSON Schema:
        \(schema.jsonString)
        When you refer to an email, use its ref exactly as given in the context (for example "M1"). Never invent refs.
        """
    }

    /// Parses and validates `completion`, then decodes it as `T`.
    ///
    /// - Parameter context: the context the request was built from. `.messageReference` values must be among its refs.
    public static func decode<T: Decodable>(
        _ type: T.Type, from completion: AICompletion, schema: JSONSchema, context: PromptContext?
    ) throws(AIOutputError) -> T {
        guard completion.finishReason != .length else { throw .truncated }
        let value = try validate(completion.text, schema: schema, references: context?.references ?? [])
        do {
            let data = try JSONEncoder().encode(value)
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw .decoding(String(describing: error))
        }
    }

    /// Parses `text` and checks it against `schema`. Returns the parsed value.
    public static func validate(_ text: String, schema: JSONSchema, references: Set<String>) throws(AIOutputError) -> JSONValue {
        guard let json = extractJSON(from: text) else { throw .noJSON }
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        } catch {
            throw .malformedJSON(String(describing: error))
        }
        let problems = schema.violations(in: value, references: references)
        let unknown = problems.filter { $0.contains("unknown message reference") }
        if !unknown.isEmpty { throw .unknownMessageReferences(unknown) }
        if !problems.isEmpty { throw .schemaViolations(problems) }
        return value
    }

    /// The JSON in a model answer. Small models often wrap it in a code fence or add a sentence around it;
    /// this takes the first complete top-level object or array, honouring strings and escapes.
    static func extractJSON(from text: String) -> String? {
        let characters = Array(text)
        guard let start = characters.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        for index in start..<characters.count {
            let character = characters[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"": inString = true
            case "{", "[": depth += 1
            case "}", "]":
                depth -= 1
                if depth == 0 { return String(characters[start...index]) }
            default: break
            }
        }
        return nil
    }
}
