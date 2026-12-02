import Foundation

/// A parsed JSON value.
public enum JSONValue: Equatable, Sendable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }  // Type probe; failure means "not this type".
        else if let value = try? container.decode(Double.self) { self = .number(value) }  // Type probe.
        else if let value = try? container.decode(String.self) { self = .string(value) }  // Type probe.
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }  // Type probe.
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var typeName: String {
        switch self {
        case .string: "string"
        case .number: "number"
        case .bool: "boolean"
        case .object: "object"
        case .array: "array"
        case .null: "null"
        }
    }
}

/// The subset of JSON Schema SlateMail uses for structured output. It renders to standard JSON Schema for
/// providers that constrain decoding, and validates answers locally, because not every runtime enforces schemas.
public indirect enum JSONSchema: Equatable, Sendable {
    public struct Property: Equatable, Sendable {
        public let name: String
        public let schema: JSONSchema
        public let isRequired: Bool

        public init(_ name: String, _ schema: JSONSchema, required: Bool = true) {
            self.name = name
            self.schema = schema
            self.isRequired = required
        }
    }

    case string(description: String? = nil, enumValues: [String]? = nil, maxLength: Int? = nil)
    /// A citation key from the prompt context (for example "M3"). Validated against the context's keys.
    case messageReference(description: String? = nil)
    case number(description: String? = nil)
    case integer(description: String? = nil)
    case boolean(description: String? = nil)
    case array(items: JSONSchema, description: String? = nil, maxItems: Int? = nil)
    case object(properties: [Property], description: String? = nil)
    /// The value may also be JSON `null`.
    case nullable(JSONSchema)

    /// Standard JSON Schema (draft 2020-12 subset). Objects are closed (`additionalProperties: false`).
    public var jsonObject: JSONValue {
        switch self {
        case .string(let description, let enumValues, let maxLength):
            var object: [String: JSONValue] = ["type": .string("string")]
            if let description { object["description"] = .string(description) }
            if let enumValues { object["enum"] = .array(enumValues.map(JSONValue.string)) }
            if let maxLength { object["maxLength"] = .number(Double(maxLength)) }
            return .object(object)
        case .messageReference(let description):
            return .object([
                "type": .string("string"),
                "description": .string(description ?? "The ref of a message in the context, for example \"M1\"."),
            ])
        case .number(let description):
            return Self.primitive("number", description)
        case .integer(let description):
            return Self.primitive("integer", description)
        case .boolean(let description):
            return Self.primitive("boolean", description)
        case .array(let items, let description, let maxItems):
            var object: [String: JSONValue] = ["type": .string("array"), "items": items.jsonObject]
            if let description { object["description"] = .string(description) }
            if let maxItems { object["maxItems"] = .number(Double(maxItems)) }
            return .object(object)
        case .object(let properties, let description):
            var object: [String: JSONValue] = [
                "type": .string("object"),
                "properties": .object(Dictionary(uniqueKeysWithValues: properties.map { ($0.name, $0.schema.jsonObject) })),
                "required": .array(properties.filter(\.isRequired).map { .string($0.name) }),
                "additionalProperties": .bool(false),
            ]
            if let description { object["description"] = .string(description) }
            return .object(object)
        case .nullable(let inner):
            guard case .object(var object) = inner.jsonObject, case .string(let type)? = object["type"] else {
                return inner.jsonObject
            }
            object["type"] = .array([.string(type), .string("null")])
            if object["enum"] != nil, case .array(let values)? = object["enum"] { object["enum"] = .array(values + [.null]) }
            return .object(object)
        }
    }

    /// The schema as compact JSON text, for prompts.
    public var jsonString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a JSONValue tree of strings, numbers, booleans and containers can't fail.
        return (try? String(decoding: encoder.encode(jsonObject), as: UTF8.self)) ?? "{}"
    }

    private static func primitive(_ type: String, _ description: String?) -> JSONValue {
        var object: [String: JSONValue] = ["type": .string(type)]
        if let description { object["description"] = .string(description) }
        return .object(object)
    }

    /// Validates `value`, returning every violation with its JSON path. `references` are the citation keys
    /// that `.messageReference` values may use.
    public func violations(in value: JSONValue, references: Set<String>, path: String = "$") -> [String] {
        switch (self, value) {
        case (.nullable, .null):
            return []
        case (.nullable(let inner), _):
            return inner.violations(in: value, references: references, path: path)
        case (.string(_, let enumValues, let maxLength), .string(let string)):
            var problems: [String] = []
            if let enumValues, !enumValues.contains(string) {
                problems.append("\(path): \"\(string)\" isn't one of \(enumValues.joined(separator: ", "))")
            }
            if let maxLength, string.count > maxLength {
                problems.append("\(path): longer than \(maxLength) characters")
            }
            return problems
        case (.messageReference, .string(let reference)):
            return references.contains(reference) ? [] : ["\(path): unknown message reference \"\(reference)\""]
        case (.number, .number), (.boolean, .bool):
            return []
        case (.integer, .number(let number)):
            return number.rounded() == number ? [] : ["\(path): expected an integer"]
        case (.array(let items, _, let maxItems), .array(let elements)):
            var problems: [String] = []
            if let maxItems, elements.count > maxItems { problems.append("\(path): more than \(maxItems) items") }
            for (index, element) in elements.enumerated() {
                problems += items.violations(in: element, references: references, path: "\(path)[\(index)]")
            }
            return problems
        case (.object(let properties, _), .object(let object)):
            var problems: [String] = []
            let known = Set(properties.map(\.name))
            for key in object.keys.sorted() where !known.contains(key) {
                problems.append("\(path): unexpected property \"\(key)\"")
            }
            for property in properties {
                if let child = object[property.name] {
                    problems += property.schema.violations(in: child, references: references, path: "\(path).\(property.name)")
                } else if property.isRequired {
                    problems.append("\(path): missing \"\(property.name)\"")
                }
            }
            return problems
        default:
            return ["\(path): expected \(expectedType), got \(value.typeName)"]
        }
    }

    private var expectedType: String {
        switch self {
        case .string, .messageReference: "string"
        case .number: "number"
        case .integer: "integer"
        case .boolean: "boolean"
        case .array: "array"
        case .object: "object"
        case .nullable(let inner): "\(inner.expectedType) or null"
        }
    }
}
