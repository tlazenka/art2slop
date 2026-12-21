import Foundation

/// The subset of JSON Schema 2020-12 that art2slop-codegen turns into Swift.
public struct SchemaDocument: Equatable, Sendable {
    /// The schema's `$id`.
    public var id: String
    /// `x-swift.name`: names the generated files and the models list.
    public var name: String
    /// `x-swift.modelPrefix`: prepended to each entity's name for its SwiftData model.
    public var modelPrefix: String
    public var description: String?
    /// The `$defs` entries, in document order.
    public var entities: [Entity]

    public func entity(named name: String) -> Entity? {
        entities.first { $0.name == name }
    }

    public func modelName(_ entity: String) -> String {
        modelPrefix + entity
    }
}

/// One `$defs` object schema: a Codable value type and a SwiftData model.
public struct Entity: Equatable, Sendable {
    public var name: String
    public var description: String?
    /// In document order.
    public var properties: [Property]

    /// The property that identifies a record: the first one marked `x-unique`.
    public var key: Property? {
        properties.first { $0.isUnique }
    }
}

public struct Property: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case scalar(ScalarType)
        /// A string with `enum` values, in document order.
        case enumeration([String])
        /// `$ref` to another entity.
        case toOne(String, Relationship)
        /// An array whose items are a `$ref` to another entity.
        case toMany(String, Relationship)
    }

    public var name: String
    public var description: String?
    public var kind: Kind
    public var isRequired: Bool
    /// `type` lists `"null"`.
    public var isNullable: Bool
    public var defaultValue: JSONValue?
    public var isUnique: Bool

    /// Its Swift type is optional: it may be null, or it is neither required
    /// nor defaulted. A list of entities is never optional.
    public var isOptional: Bool {
        if case .toMany = kind { return false }
        return isNullable || (!isRequired && defaultValue == nil)
    }

    public var relationship: Relationship? {
        switch kind {
        case .toOne(_, let relationship), .toMany(_, let relationship): return relationship
        case .scalar, .enumeration: return nil
        }
    }

    /// The entity this property refers to.
    public var target: String? {
        switch kind {
        case .toOne(let target, _), .toMany(let target, _): return target
        case .scalar, .enumeration: return nil
        }
    }

    /// A stored value rather than a relationship.
    public var isAttribute: Bool {
        relationship == nil
    }
}

public enum ScalarType: String, Equatable, Sendable {
    case string, url, date, uuid, integer, number, boolean

    public var swiftType: String {
        switch self {
        case .string: return "String"
        case .url: return "URL"
        case .date: return "Date"
        case .uuid: return "UUID"
        case .integer: return "Int"
        case .number: return "Double"
        case .boolean: return "Bool"
        }
    }

    /// Usable in `orderBy`.
    public var isComparable: Bool {
        self == .string || self == .date || self == .integer || self == .number
    }
}

/// `x-relationship`: how a property that refers to an entity is stored in SwiftData.
public struct Relationship: Equatable, Sendable {
    public enum DeleteRule: String, Equatable, Sendable {
        case nullify, cascade, deny, noAction
    }

    /// The property SwiftData adds to the target model, pointing back. It is
    /// not part of either value type.
    public var inverse: String
    public var deleteRule: DeleteRule
    /// Target properties that order a list in value copies.
    public var orderBy: [String]
}

public struct SchemaError: Error, CustomStringConvertible, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

extension SchemaDocument {
    /// Reads and checks a schema. Unsupported keywords are errors rather than
    /// being ignored, so nothing in the file is silently left out of the Swift.
    public static func parse(_ text: String) throws -> SchemaDocument {
        let root: JSONValue
        do {
            root = try JSONValue.parse(text)
        } catch let error as JSONParseError {
            throw SchemaError("The schema is not valid JSON: \(error)")
        }
        return try SchemaReader(root: root).document()
    }
}

/// Swift names used by the generated code.
enum Naming {
    /// Swift keywords, which cannot be bare identifiers.
    static let keywords: Set<String> = [
        "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import", "init",
        "inout", "internal", "let", "open", "operator", "private", "precedencegroup", "protocol", "public",
        "rethrows", "static", "struct", "subscript", "typealias", "var", "break", "case", "catch", "continue",
        "default", "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return",
        "throw", "switch", "where", "while", "as", "false", "is", "nil", "self", "super", "throws", "true",
        "try", "await", "any", "some", "Any", "Self", "Type", "Protocol",
    ]

    /// Names the generated code, Codable, SwiftData or Core Data already use.
    static let generated: Set<String> = [
        "description", "hashValue", "value", "update", "persistentModelID", "modelContext", "hasChanges",
        "isDeleted", "entity", "objectID", "CodingKeys",
    ]

    static func isTypeName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, isUpper(first) else { return false }
        return isIdentifierBody(name) && !keywords.contains(name) && !generated.contains(name)
    }

    static func isPropertyName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, isLower(first) else { return false }
        return isIdentifierBody(name) && !keywords.contains(name) && !generated.contains(name)
    }

    private static func isUpper(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 65 && scalar.value <= 90
    }

    private static func isLower(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 97 && scalar.value <= 122
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 48 && scalar.value <= 57
    }

    private static func isIdentifierBody(_ name: String) -> Bool {
        name.unicodeScalars.allSatisfy { isUpper($0) || isLower($0) || isDigit($0) }
    }

    static func upperFirst(_ name: String) -> String {
        name.prefix(1).uppercased() + String(name.dropFirst())
    }

    static func lowerFirst(_ name: String) -> String {
        name.prefix(1).lowercased() + String(name.dropFirst())
    }

    /// The Swift case for an enum value: `e-book` is `eBook`.
    static func caseName(_ raw: String) -> String {
        let parts = raw.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        guard let first = parts.first else { return "value" }
        var name = lowerFirst(first) + parts.dropFirst().map(upperFirst).joined()
        if let initial = name.first, initial.isNumber {
            name = "_" + name
        }
        return keywords.contains(name) ? "`\(name)`" : name
    }
}

private struct SchemaReader {
    let root: JSONValue

    static let rootKeywords: Set<String> = ["$schema", "$id", "title", "description", "x-swift", "$defs"]
    static let entityKeywords: Set<String> = ["type", "title", "description", "properties", "required", "additionalProperties"]
    /// Validation keywords that do not change the Swift type are accepted and left to validators.
    static let propertyKeywords: Set<String> = [
        "type", "title", "description", "format", "enum", "default", "$ref", "items", "x-unique", "x-relationship",
        "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "minLength", "maxLength", "pattern", "examples",
    ]

    func document() throws -> SchemaDocument {
        guard let members = root.members else { throw SchemaError("The schema must be a JSON object.") }
        try checkKeywords(members, allowed: Self.rootKeywords, at: "the schema root")
        guard let id = root["$id"]?.string, !id.isEmpty else { throw SchemaError("The schema needs a $id.") }
        guard let swift = root["x-swift"], let swiftMembers = swift.members else {
            throw SchemaError("The schema root needs an x-swift object with a name and a modelPrefix.")
        }
        try checkKeywords(swiftMembers, allowed: ["name", "modelPrefix"], at: "x-swift")
        guard let name = swift["name"]?.string, Naming.isTypeName(name) else {
            throw SchemaError("x-swift.name must be an UpperCamelCase Swift name.")
        }
        guard let prefix = swift["modelPrefix"]?.string, Naming.isTypeName(prefix) else {
            throw SchemaError("x-swift.modelPrefix must be an UpperCamelCase Swift name: models and values need different names.")
        }
        guard let definitions = root["$defs"]?.members, !definitions.isEmpty else {
            throw SchemaError("The schema needs at least one entity under $defs.")
        }
        let names = Set(definitions.map(\.key))
        let entities = try definitions.map { try entity($0.key, $0.value, entityNames: names) }
        for entity in entities where names.contains(prefix + entity.name) {
            throw SchemaError("$defs/\(entity.name): its model name \(prefix + entity.name) is also an entity's name.")
        }
        try checkRelationships(entities)
        return SchemaDocument(id: id, name: name, modelPrefix: prefix, description: root["description"]?.string, entities: entities)
    }

    func entity(_ name: String, _ value: JSONValue, entityNames: Set<String>) throws -> Entity {
        let at = "$defs/\(name)"
        guard Naming.isTypeName(name) else { throw SchemaError("\(at): an entity name must be an UpperCamelCase Swift name.") }
        guard let members = value.members else { throw SchemaError("\(at) must be an object schema.") }
        try checkKeywords(members, allowed: Self.entityKeywords, at: at)
        guard value["type"]?.string == "object" else { throw SchemaError("\(at) must have type \"object\".") }
        if let additional = value["additionalProperties"], additional.bool == nil {
            throw SchemaError("\(at): additionalProperties must be true or false.")
        }
        guard let properties = value["properties"]?.members, !properties.isEmpty else {
            throw SchemaError("\(at) needs at least one property.")
        }
        let required = try strings(value["required"] ?? .array([]), at: "\(at)/required")
        let propertyNames = Set(properties.map(\.key))
        for field in required where !propertyNames.contains(field) {
            throw SchemaError("\(at)/required names \(field), which is not one of its properties.")
        }
        let parsed = try properties.map { member in
            try property(member.key, member.value, required: required.contains(member.key),
                         entityNames: entityNames, at: "\(at)/properties/\(member.key)")
        }
        let entity = Entity(name: name, description: value["description"]?.string, properties: parsed)
        if let identifier = parsed.first(where: { $0.name == "id" }), identifier != entity.key {
            throw SchemaError("\(at)/properties/id: id is the Identifiable identity, so it must be the first x-unique property.")
        }
        return entity
    }

    func property(_ name: String, _ value: JSONValue, required: Bool, entityNames: Set<String>, at: String) throws -> Property {
        guard Naming.isPropertyName(name) else {
            throw SchemaError("\(at): a property name must be a lowerCamelCase Swift name that the generated code does not use.")
        }
        guard let members = value.members else { throw SchemaError("\(at) must be an object schema.") }
        try checkKeywords(members, allowed: Self.propertyKeywords, at: at)
        let unique = value["x-unique"]
        if let unique, unique.bool == nil {
            throw SchemaError("\(at): x-unique must be true or false.")
        }
        let isUnique = unique?.bool ?? false
        var isNullable = false
        let kind: Property.Kind
        if let reference = value["$ref"] {
            guard value["type"] == nil, value["items"] == nil else {
                throw SchemaError("\(at): a $ref property takes no type or items.")
            }
            guard !required else {
                throw SchemaError("\(at): a property that refers to one entity must not be required.")
            }
            kind = .toOne(try target(reference, entityNames: entityNames, at: at),
                          try relationship(value, toMany: false, at: at))
        } else if value["type"]?.string == "array" {
            guard let items = value["items"], let reference = items["$ref"], items.members?.count == 1 else {
                throw SchemaError("\(at): an array must list entities, with items {\"$ref\": \"#/$defs/<Entity>\"}.")
            }
            kind = .toMany(try target(reference, entityNames: entityNames, at: at),
                           try relationship(value, toMany: true, at: at))
        } else {
            guard value["x-relationship"] == nil else {
                throw SchemaError("\(at): x-relationship belongs on a property that refers to an entity.")
            }
            guard value["items"] == nil else { throw SchemaError("\(at): items is only for an array of entities.") }
            if let cases = value["enum"] {
                guard value["type"]?.string == "string", value["format"] == nil else {
                    throw SchemaError("\(at): an enum must have type \"string\" and no format.")
                }
                let values = try strings(cases, at: "\(at)/enum")
                guard !values.isEmpty, Set(values).count == values.count else {
                    throw SchemaError("\(at): an enum needs at least one value, each listed once.")
                }
                guard Set(values.map(Naming.caseName)).count == values.count else {
                    throw SchemaError("\(at): the enum values must have distinct Swift case names.")
                }
                kind = .enumeration(values)
            } else {
                let (type, nullable) = try scalar(value, at: at)
                kind = .scalar(type)
                isNullable = nullable
            }
        }
        let defaultValue = value["default"]
        if let defaultValue {
            try checkDefault(defaultValue, kind: kind, at: at)
        }
        if isUnique {
            guard required, !isNullable, case .scalar(let type) = kind, type == .string || type == .integer || type == .uuid else {
                throw SchemaError("\(at): x-unique needs a required, non-null string, integer or uuid property.")
            }
        }
        return Property(
            name: name,
            description: value["description"]?.string,
            kind: kind,
            isRequired: required,
            isNullable: isNullable,
            defaultValue: defaultValue,
            isUnique: isUnique
        )
    }

    func scalar(_ value: JSONValue, at: String) throws -> (ScalarType, nullable: Bool) {
        var types: [String]
        if let single = value["type"]?.string {
            types = [single]
        } else if let list = value["type"]?.array {
            types = try strings(.array(list), at: "\(at)/type")
        } else {
            throw SchemaError("\(at) needs a type.")
        }
        let nullable = types.contains("null")
        types.removeAll { $0 == "null" }
        guard types.count == 1 else { throw SchemaError("\(at) must have exactly one type besides null.") }
        if let format = value["format"], format.string == nil {
            throw SchemaError("\(at): format must be a string.")
        }
        let format = value["format"]?.string ?? ""
        switch (types[0], format) {
        case ("string", ""): return (.string, nullable)
        case ("string", "uri"): return (.url, nullable)
        case ("string", "date-time"): return (.date, nullable)
        case ("string", "uuid"): return (.uuid, nullable)
        case ("integer", ""): return (.integer, nullable)
        case ("number", ""): return (.number, nullable)
        case ("boolean", ""): return (.boolean, nullable)
        default:
            let described = format.isEmpty ? types[0] : "\(types[0]) with format \(format)"
            throw SchemaError("\(at): \(described) is not supported.")
        }
    }

    func relationship(_ value: JSONValue, toMany: Bool, at: String) throws -> Relationship {
        guard let object = value["x-relationship"], let members = object.members else {
            throw SchemaError("\(at) refers to an entity, so it needs an x-relationship object naming its inverse.")
        }
        try checkKeywords(members, allowed: ["inverse", "deleteRule", "orderBy"], at: "\(at)/x-relationship")
        guard let inverse = object["inverse"]?.string, Naming.isPropertyName(inverse) else {
            throw SchemaError("\(at)/x-relationship: inverse must be a lowerCamelCase Swift name that the generated code does not use.")
        }
        var rule = Relationship.DeleteRule.nullify
        if let text = object["deleteRule"] {
            guard let name = text.string, let parsed = Relationship.DeleteRule(rawValue: name) else {
                throw SchemaError("\(at)/x-relationship: deleteRule must be nullify, cascade, deny or noAction.")
            }
            rule = parsed
        }
        let orderBy = try strings(object["orderBy"] ?? .array([]), at: "\(at)/x-relationship/orderBy")
        guard orderBy.isEmpty || toMany else {
            throw SchemaError("\(at)/x-relationship: orderBy is only for an array of entities.")
        }
        return Relationship(inverse: inverse, deleteRule: rule, orderBy: orderBy)
    }

    func target(_ reference: JSONValue, entityNames: Set<String>, at: String) throws -> String {
        let prefix = "#/$defs/"
        guard let text = reference.string, text.hasPrefix(prefix) else {
            throw SchemaError("\(at): $ref must point at \"#/$defs/<Entity>\".")
        }
        let name = String(text.dropFirst(prefix.count))
        guard entityNames.contains(name) else {
            throw SchemaError("\(at): $ref names \(name), which is not an entity.")
        }
        return name
    }

    func checkDefault(_ value: JSONValue, kind: Property.Kind, at: String) throws {
        let supported: Bool
        switch kind {
        case .scalar(.string):
            supported = value.string != nil
        case .scalar(.integer):
            supported = value.number.map { !$0.contains(".") && !$0.contains("e") && !$0.contains("E") } ?? false
        case .scalar(.number):
            supported = value.number != nil
        case .scalar(.boolean):
            supported = value.bool != nil
        case .scalar:
            supported = false
        case .enumeration(let values):
            supported = value.string.map { values.contains($0) } ?? false
        case .toMany:
            supported = value.array?.isEmpty == true
        case .toOne:
            supported = false
        }
        guard supported else {
            throw SchemaError("\(at): this default is not supported for the property's type.")
        }
    }

    /// Inverses must not collide with the target's properties or with each
    /// other, and a list can only be ordered by comparable, non-optional values.
    func checkRelationships(_ entities: [Entity]) throws {
        var inverses: [String: Set<String>] = [:]
        for entity in entities {
            for property in entity.properties {
                guard let relationship = property.relationship, let targetName = property.target,
                      let target = entities.first(where: { $0.name == targetName }) else { continue }
                let at = "$defs/\(entity.name)/properties/\(property.name)/x-relationship"
                if target.properties.contains(where: { $0.name == relationship.inverse }) {
                    throw SchemaError("\(at): \(targetName) already has a property named \(relationship.inverse).")
                }
                guard inverses[targetName, default: []].insert(relationship.inverse).inserted else {
                    throw SchemaError("\(at): another relationship already uses \(targetName).\(relationship.inverse) as its inverse.")
                }
                for field in relationship.orderBy {
                    guard let key = target.properties.first(where: { $0.name == field }),
                          case .scalar(let type) = key.kind, type.isComparable, !key.isOptional else {
                        throw SchemaError("\(at): orderBy \(field) must be a non-optional string, integer, number or date-time property of \(targetName).")
                    }
                }
            }
        }
    }

    func checkKeywords(_ members: [JSONMember], allowed: Set<String>, at: String) throws {
        for member in members where !allowed.contains(member.key) {
            throw SchemaError("\(at): \(member.key) is not supported here.")
        }
    }

    func strings(_ value: JSONValue, at: String) throws -> [String] {
        guard let values = value.array else { throw SchemaError("\(at) must be an array of strings.") }
        return try values.map { item in
            guard let text = item.string else { throw SchemaError("\(at) must be an array of strings.") }
            return text
        }
    }
}
