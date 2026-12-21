import Foundation

/// The JSON Schemas shipped in TelevisionSchema/json-schema, by $id.
public struct SchemaRegistry: Sendable {
    public let schemas: [String: JSONValue]

    public init(schemas: [String: JSONValue]) {
        self.schemas = schemas
    }

    public init(bundle: SchemaBundle) throws {
        var schemas: [String: JSONValue] = [:]
        for (schemaID, resource) in SchemaManifest.jsonSchemas {
            schemas[schemaID] = try bundle.json(resource)
        }
        self.init(schemas: schemas)
    }

    /// Resolves a $ref relative to the schema `baseID`, returning the target's
    /// schema ID (for further relative references) and the subschema.
    func resolve(_ reference: String, from baseID: String) -> (schemaID: String, schema: JSONValue)? {
        let parts = reference.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let base = parts.first.map(String.init) ?? ""
        let schemaID = base.isEmpty ? baseID : base
        guard let document = schemas[schemaID] else { return nil }
        let fragment = parts.count > 1 ? String(parts[1]) : ""
        guard let target = fragment.isEmpty ? document : document.value(at: fragment) else { return nil }
        return (schemaID: schemaID, schema: target)
    }
}

public struct ValidationIssue: Equatable, Sendable, CustomStringConvertible {
    /// A JSON Pointer to the offending value, "" for the document itself.
    public let instancePath: String
    public let keyword: String
    public let message: String

    public var description: String {
        "\(instancePath.isEmpty ? "/" : instancePath): \(message) (\(keyword))"
    }
}

/// A JSON Schema 2020-12 validator for the keyword subset that
/// scripts/television_schema.py allows in document schemas: type, enum, const,
/// properties, required, additionalProperties, items, minItems, maxItems,
/// uniqueItems, minimum, maximum, exclusiveMinimum, exclusiveMaximum,
/// minLength, maxLength, pattern, allOf, anyOf, oneOf, if/then/else and $ref.
/// Annotations (title, description, default, x-ui, format) do not validate.
/// The shared document fixtures check it against the reference validator.
public struct JSONSchemaValidator: Sendable {
    public let registry: SchemaRegistry

    public init(registry: SchemaRegistry) {
        self.registry = registry
    }

    public func validate(_ instance: JSONValue, schemaID: String) -> [ValidationIssue] {
        guard let schema = registry.schemas[schemaID] else {
            return [ValidationIssue(instancePath: "", keyword: "$id", message: "unknown schema \(schemaID)")]
        }
        var issues: [ValidationIssue] = []
        check(instance, against: schema, baseID: schemaID, path: "", issues: &issues)
        return issues
    }

    /// The keywords this validator evaluates or may safely ignore. A schema
    /// using any other keyword fails closed instead of validating loosely.
    static let knownKeywords: Set<String> = [
        "$schema", "$id", "$defs", "$ref", "$comment", "title", "description", "default", "examples", "x-ui",
        "type", "enum", "const", "properties", "required", "additionalProperties", "items", "minItems", "maxItems",
        "uniqueItems", "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "minLength", "maxLength",
        "pattern", "allOf", "anyOf", "oneOf", "if", "then", "else",
    ]

    private func check(_ instance: JSONValue, against schema: JSONValue, baseID: String, path: String,
                       issues: inout [ValidationIssue]) {
        guard case .object(let keywords) = schema else {
            if schema == .bool(false) {
                issues.append(ValidationIssue(instancePath: path, keyword: "false", message: "no value is allowed"))
            }
            return
        }
        func fail(_ keyword: String, _ message: String) {
            issues.append(ValidationIssue(instancePath: path, keyword: keyword, message: message))
        }
        for keyword in keywords.keys.sorted() where !Self.knownKeywords.contains(keyword) {
            fail(keyword, "the schema keyword \(keyword) is not supported")
        }

        if let reference = keywords["$ref"]?.stringValue {
            if let resolved = registry.resolve(reference, from: baseID) {
                check(instance, against: resolved.schema, baseID: resolved.schemaID, path: path, issues: &issues)
            } else {
                fail("$ref", "unresolvable reference \(reference)")
            }
        }
        if let type = keywords["type"] {
            let allowed: [String]
            switch type {
            case .string(let name): allowed = [name]
            case .array(let names): allowed = names.compactMap { $0.stringValue }
            default: allowed = []
            }
            if !allowed.contains(where: { Self.matches(instance, type: $0) }) {
                fail("type", "expected \(allowed.joined(separator: " or "))")
            }
        }
        if case .array(let values)? = keywords["enum"], !values.contains(where: { Self.equal($0, instance) }) {
            fail("enum", "not one of the allowed values")
        }
        if let constant = keywords["const"], !Self.equal(constant, instance) {
            fail("const", "must equal \(constant.canonicalText)")
        }

        switch instance {
        case .number(let number):
            if let minimum = keywords["minimum"]?.numberValue, number < minimum { fail("minimum", "below \(minimum)") }
            if let maximum = keywords["maximum"]?.numberValue, number > maximum { fail("maximum", "above \(maximum)") }
            if let bound = keywords["exclusiveMinimum"]?.numberValue, number <= bound {
                fail("exclusiveMinimum", "not above \(bound)")
            }
            if let bound = keywords["exclusiveMaximum"]?.numberValue, number >= bound {
                fail("exclusiveMaximum", "not below \(bound)")
            }
        case .string(let text):
            let length = text.unicodeScalars.count
            if let minimum = keywords["minLength"]?.numberValue, Double(length) < minimum {
                fail("minLength", "shorter than \(Int(minimum))")
            }
            if let maximum = keywords["maxLength"]?.numberValue, Double(length) > maximum {
                fail("maxLength", "longer than \(Int(maximum))")
            }
            if let pattern = keywords["pattern"]?.stringValue {
                if let expression = try? NSRegularExpression(pattern: pattern) {
                    let range = NSRange(text.startIndex..<text.endIndex, in: text)
                    if expression.firstMatch(in: text, range: range) == nil { fail("pattern", "does not match \(pattern)") }
                } else {
                    fail("pattern", "invalid pattern \(pattern)")
                }
            }
        case .array(let items):
            if let minimum = keywords["minItems"]?.numberValue, Double(items.count) < minimum {
                fail("minItems", "fewer than \(Int(minimum)) items")
            }
            if let maximum = keywords["maxItems"]?.numberValue, Double(items.count) > maximum {
                fail("maxItems", "more than \(Int(maximum)) items")
            }
            if keywords["uniqueItems"] == .bool(true) {
                for (index, item) in items.enumerated() where items[..<index].contains(where: { Self.equal($0, item) }) {
                    fail("uniqueItems", "item \(index) repeats an earlier item")
                    break
                }
            }
            if let itemSchema = keywords["items"] {
                for (index, item) in items.enumerated() {
                    check(item, against: itemSchema, baseID: baseID, path: "\(path)/\(index)", issues: &issues)
                }
            }
        case .object(let members):
            if case .array(let required)? = keywords["required"] {
                for name in required.compactMap({ $0.stringValue }) where members[name] == nil {
                    fail("required", "missing \(name)")
                }
            }
            var properties: [String: JSONValue] = [:]
            if case .object(let declared)? = keywords["properties"] { properties = declared }
            for (name, value) in members.sorted(by: { $0.key < $1.key }) {
                let childPath = "\(path)/\(name)"
                if let propertySchema = properties[name] {
                    check(value, against: propertySchema, baseID: baseID, path: childPath, issues: &issues)
                } else if let additional = keywords["additionalProperties"] {
                    if additional == .bool(false) {
                        issues.append(ValidationIssue(instancePath: childPath, keyword: "additionalProperties",
                                                      message: "\(name) is not allowed"))
                    } else {
                        check(value, against: additional, baseID: baseID, path: childPath, issues: &issues)
                    }
                }
            }
        default:
            break
        }

        if case .array(let schemas)? = keywords["allOf"] {
            for subschema in schemas {
                check(instance, against: subschema, baseID: baseID, path: path, issues: &issues)
            }
        }
        if case .array(let schemas)? = keywords["anyOf"] {
            if !schemas.contains(where: { passes(instance, $0, baseID: baseID) }) {
                fail("anyOf", "matches none of the alternatives")
            }
        }
        if case .array(let schemas)? = keywords["oneOf"] {
            let count = schemas.filter { passes(instance, $0, baseID: baseID) }.count
            if count != 1 { fail("oneOf", "matches \(count) alternatives instead of one") }
        }
        if let condition = keywords["if"] {
            if passes(instance, condition, baseID: baseID) {
                if let then = keywords["then"] { check(instance, against: then, baseID: baseID, path: path, issues: &issues) }
            } else if let otherwise = keywords["else"] {
                check(instance, against: otherwise, baseID: baseID, path: path, issues: &issues)
            }
        }
    }

    private func passes(_ instance: JSONValue, _ schema: JSONValue, baseID: String) -> Bool {
        var issues: [ValidationIssue] = []
        check(instance, against: schema, baseID: baseID, path: "", issues: &issues)
        return issues.isEmpty
    }

    static func matches(_ instance: JSONValue, type: String) -> Bool {
        switch (type, instance) {
        case ("null", .null), ("boolean", .bool), ("string", .string), ("array", .array), ("object", .object),
             ("number", .number):
            return true
        case ("integer", .number(let value)):
            return value.rounded(.towardZero) == value
        default:
            return false
        }
    }

    /// JSON Schema equality: numbers compare mathematically, objects ignore order.
    static func equal(_ left: JSONValue, _ right: JSONValue) -> Bool {
        left == right
    }
}
