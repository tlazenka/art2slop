import Foundation

/// Small helpers for writing Swift source text.
enum SwiftText {
    /// `///` lines for a description, one per line of its text.
    static func docComment(_ text: String?, indent: String) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            line.isEmpty ? indent + "///" : indent + "/// " + String(line)
        }
    }

    /// A Swift string literal for `value`.
    static func stringLiteral(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    /// The Swift expression for a schema `default`. An enum value is a case of
    /// the value type, or its raw string where a model stores it.
    static func literal(_ value: JSONValue, for property: Property, rawEnum: Bool) -> String {
        switch value {
        case .string(let text):
            if case .enumeration = property.kind, !rawEnum {
                return "." + Naming.caseName(text)
            }
            return stringLiteral(text)
        case .number(let text):
            return text
        case .bool(let flag):
            return flag ? "true" : "false"
        case .array:
            return "[]"
        case .object, .null:
            return "nil"
        }
    }

    /// The value type for an enum property, nested in its entity's struct.
    static func enumTypeName(_ property: Property) -> String {
        Naming.upperFirst(property.name)
    }
}
