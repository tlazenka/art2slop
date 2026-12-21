import Foundation

/// A JSON document as plain values. Numbers are Doubles: JSON Schema treats
/// 3 and 3.0 as the same integer, and every integer the schemas allow
/// (microsecond timestamps included) is exact below 2^53.
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public static func parse(_ text: String) throws -> JSONValue {
        try parse(Data(text.utf8))
    }

    /// Sorted keys, no insignificant whitespace, only the escapes JSON
    /// requires: the same text as Python's
    /// json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    /// for the integers, strings, booleans and nulls that documents contain.
    public var canonicalText: String {
        var output = ""
        write(into: &output)
        return output
    }

    public subscript(member: String) -> JSONValue? {
        if case .object(let members) = self { return members[member] }
        return nil
    }

    /// The value at a JSON Pointer of object members, such as "/stop/afterItems".
    public func value(at pointer: String) -> JSONValue? {
        var current: JSONValue? = self
        for part in JSONValue.pointerParts(pointer) {
            current = current?[part]
        }
        return current
    }

    /// A copy with the member at `pointer` replaced, or removed when `value` is nil.
    /// Intermediate objects are created as needed.
    public func setting(_ value: JSONValue?, at pointer: String) -> JSONValue {
        let parts = JSONValue.pointerParts(pointer)
        return JSONValue.set(value, parts: parts[...], in: self)
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var integerValue: Int64? {
        guard case .number(let value) = self, value.rounded(.towardZero) == value,
              abs(value) <= 9_007_199_254_740_992 else { return nil }
        return Int64(value)
    }

    static func pointerParts(_ pointer: String) -> [String] {
        pointer.split(separator: "/", omittingEmptySubsequences: true).map {
            $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        }
    }

    private static func set(_ value: JSONValue?, parts: ArraySlice<String>, in node: JSONValue) -> JSONValue {
        guard let first = parts.first else { return value ?? .null }
        var members: [String: JSONValue] = [:]
        if case .object(let existing) = node { members = existing }
        if parts.count == 1 {
            members[first] = value
        } else {
            members[first] = set(value, parts: parts.dropFirst(), in: members[first] ?? .object([:]))
        }
        return .object(members)
    }

    private func write(into output: inout String) {
        switch self {
        case .null:
            output += "null"
        case .bool(let value):
            output += value ? "true" : "false"
        case .number(let value):
            output += JSONValue.numberText(value)
        case .string(let value):
            JSONValue.writeString(value, into: &output)
        case .array(let values):
            output += "["
            for (index, value) in values.enumerated() {
                if index > 0 { output += "," }
                value.write(into: &output)
            }
            output += "]"
        case .object(let members):
            output += "{"
            let keys = members.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
            for (index, key) in keys.enumerated() {
                if index > 0 { output += "," }
                JSONValue.writeString(key, into: &output)
                output += ":"
                members[key]?.write(into: &output)
            }
            output += "}"
        }
    }

    static func numberText(_ value: Double) -> String {
        if value.rounded(.towardZero) == value, abs(value) <= 9_007_199_254_740_992 {
            return String(Int64(value))
        }
        return String(value)
    }

    private static func writeString(_ value: String, into output: inout String) {
        output += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    output += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }
}

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if let integer = integerValue { try container.encode(integer) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

extension JSONValue {
    /// Round-trips a Codable value (such as a generated document type) through JSON.
    public init<Value: Encodable>(encoding value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self = try JSONValue.parse(try encoder.encode(value))
    }

    public func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try JSONDecoder().decode(Value.self, from: Data(canonicalText.utf8))
    }
}
