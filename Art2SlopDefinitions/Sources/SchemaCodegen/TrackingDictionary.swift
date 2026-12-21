import Foundation

/// art2slop's local event dictionary. Keep file order for Swift declarations
/// and argument lists, even when a key occurs on more than one event.
struct TrackingDictionary {
    static let stringLimit = 100

    enum Kind: String {
        case string, int, double
    }

    struct Parameter {
        let key: String
        let kind: Kind
        let required: Bool
        let values: [String]
        let description: String

        var name: String { identifier(key) }
        var isConstant: Bool { required && values.count == 1 }
        var isChoice: Bool { !values.isEmpty && !isConstant }
        var typeName: String { isChoice ? Naming.upperFirst(name) : Naming.upperFirst(kind.rawValue) }
    }

    struct Event {
        let key: String
        let description: String
        var parameters: [Parameter] = []

        var name: String { identifier(key) }
    }

    private(set) var events: [Event] = []
    private(set) var automatic: [Parameter] = []
    private(set) var keys: [String] = []
    private(set) var choices: [Parameter] = []

    private static let header = ["event", "parameter", "type", "required", "values", "description"]

    init(_ text: String) throws {
        let rows = try CSVReader.read(text)
        guard rows.first?.fields == Self.header else {
            throw SchemaError("Expected header \(Self.header.joined(separator: ",")).")
        }
        for row in rows.dropFirst() {
            do {
                try add(row.fields)
            } catch let error as SchemaError {
                throw SchemaError("line \(row.line): \(error.message)")
            }
        }
        guard !events.isEmpty else { throw SchemaError("The dictionary needs at least one event.") }
    }

    private mutating func add(_ fields: [String]) throws {
        guard fields.count == Self.header.count else {
            throw SchemaError("Expected \(Self.header.count) fields, found \(fields.count).")
        }
        let event = fields[0], key = fields[1], description = fields[5]
        if event != "*" { try Self.validate(event) }
        if key.isEmpty {
            guard event != "*", fields[2...4].allSatisfy(\.isEmpty) else {
                throw SchemaError("An event declaration has only an event and description.")
            }
            guard !events.contains(where: { $0.name == Self.identifier(event) }) else {
                throw SchemaError("Duplicate event or Swift name for \(event).")
            }
            events.append(Event(key: event, description: description))
            return
        }

        try Self.validate(key)
        // Spreadsheet applications often export Boolean cells as TRUE and FALSE.
        guard let kind = Kind(rawValue: fields[2]), let required = Bool(fields[3].lowercased()) else {
            throw SchemaError("\(key) needs type string, int or double and required true or false.")
        }
        let values = fields[4].isEmpty ? [] : fields[4].components(separatedBy: "|")
        let parameter = Parameter(key: key, kind: kind, required: required, values: values, description: description)
        if !values.isEmpty {
            guard kind == .string, values.allSatisfy({
                (1...Self.stringLimit).contains($0.count) && !$0.contains("\n")
            }) else {
                throw SchemaError("Only strings can list values. Each must contain 1 to \(Self.stringLimit) characters on one line.")
            }
            if parameter.isChoice {
                try registerChoices(parameter)
            }
        }
        if !keys.contains(key) {
            guard !keys.contains(where: { Self.identifier($0) == parameter.name }) else {
                throw SchemaError("\(key) collides with another Swift key named \(parameter.name).")
            }
            keys.append(key)
        }
        guard !automatic.contains(where: { $0.key == key }) else {
            throw SchemaError("\(key) is already an automatic parameter.")
        }
        if event == "*" {
            guard !events.contains(where: { $0.parameters.contains(where: { $0.key == key }) }) else {
                throw SchemaError("Automatic parameter \(key) is already declared on an event.")
            }
            guard automatic.count < 25 else {
                throw SchemaError("More than 25 automatic fields.")
            }
            automatic.append(parameter)
        } else {
            guard let index = events.firstIndex(where: { $0.key == event }) else {
                throw SchemaError("Declare \(event) before its parameters.")
            }
            guard !events[index].parameters.contains(where: { $0.key == key }) else {
                throw SchemaError("Duplicate parameter \(key) on \(event).")
            }
            if let other = events.lazy.flatMap(\.parameters).first(where: { $0.key == key }), other.kind != kind {
                throw SchemaError("\(key) was already declared as \(other.kind.rawValue).")
            }
            events[index].parameters.append(parameter)
        }
        if let oversized = events.first(where: { $0.parameters.count + automatic.count > 25 }) {
            throw SchemaError("\(oversized.key) exceeds 25 parameters including automatic fields.")
        }
    }

    private mutating func registerChoices(_ parameter: Parameter) throws {
        let names = parameter.values.map(Naming.caseName)
        guard Set(names).count == names.count,
              !names.contains(where: { ["rawValue", "allCases", "hashValue"].contains($0) }),
              !["Name", "Key", "Value", "TrackingEvent", "String", "Int", "Double", "Type", "Protocol",
                "CaseIterable", "Equatable", "Hashable", "Sendable"].contains(parameter.typeName) else {
            throw SchemaError("Duplicate or conflicting Swift names in the choices for \(parameter.key).")
        }
        if let other = choices.first(where: { $0.key == parameter.key }) {
            guard other.values == parameter.values else {
                throw SchemaError("Conflicting choices for \(parameter.key).")
            }
        } else {
            choices.append(parameter)
        }
    }

    static func identifier(_ key: String) -> String {
        let name = Naming.caseName(key)
        return key.hasSuffix("_id") ? String(name.dropLast(2)) + "ID" : name
    }

    private static func validate(_ key: String) throws {
        let name = identifier(key)
        guard (1...40).contains(key.utf8.count),
              key.range(of: #"^[a-z][a-z0-9]*(_[a-z0-9]+)*\z"#, options: .regularExpression) != nil,
              !["firebase_", "google_", "ga_"].contains(where: key.hasPrefix),
              !Naming.keywords.contains(key), !["rawValue", "allCases", "hashValue", "stringLimit"].contains(name) else {
            throw SchemaError("Invalid or reserved tracking name '\(key)'. Use lower snake case up to 40 characters.")
        }
    }
}
