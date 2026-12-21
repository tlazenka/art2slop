import Foundation

/// A form described by a document schema's x-ui annotations: the input for a
/// generic SwiftUI Form (sections, toggles, steppers, pickers) so that settings
/// and rule editors need no hand-written screens.
public struct FormDescriptor: Equatable, Sendable {
    public enum Presentation: String, Sendable {
        case sheet
        case push
    }

    public let schemaID: String
    public let title: String
    public let presentation: Presentation
    public let sections: [FormSection]

    public init(schemaID: String, registry: SchemaRegistry) throws {
        guard let schema = registry.schemas[schemaID], let form = schema["x-ui"],
              form["kind"]?.stringValue == "form" else {
            throw FormDescriptorError.noForm(schemaID)
        }
        guard let title = form["title"]?.stringValue,
              let presentation = form["presentation"]?.stringValue.flatMap(Presentation.init(rawValue:)),
              case .array(let sectionValues)? = form["sections"] else {
            throw FormDescriptorError.invalidAnnotation("\(schemaID) x-ui form")
        }
        var sections: [FormSection] = []
        for section in sectionValues {
            guard let id = section["id"]?.stringValue, let sectionTitle = section["title"]?.stringValue,
                  case .array(let pointers)? = section["fields"] else {
                throw FormDescriptorError.invalidAnnotation("\(schemaID) section")
            }
            var fields: [FormField] = []
            for pointer in pointers.compactMap({ $0.stringValue }) {
                fields.append(try FormField(pointer: pointer, schemaID: schemaID, registry: registry))
            }
            sections.append(FormSection(
                id: id, title: sectionTitle, footer: section["footer"]?.stringValue, fields: fields,
                visibleWhen: try section["visibleWhen"].map { try FormCondition($0) }
            ))
        }
        self.schemaID = schemaID
        self.title = title
        self.presentation = presentation
        self.sections = sections
    }
}

public struct FormSection: Equatable, Sendable {
    public let id: String
    public let title: String
    public let footer: String?
    public let fields: [FormField]
    public let visibleWhen: FormCondition?

    public func isVisible(in document: JSONValue) -> Bool {
        visibleWhen?.holds(in: document) ?? true
    }
}

public struct FormField: Equatable, Sendable {
    public enum Control: String, Sendable {
        case toggle, stepper, slider, picker, segmented, text, timeOfDay, weekdays, multiPicker, playlist, hidden
    }

    public struct Option: Equatable, Sendable {
        public let value: String
        public let label: String
    }

    public let pointer: String
    public let label: String
    public let control: Control
    public let help: String?
    public let unit: String?
    public let step: Double?
    /// Shown when an optional member is absent; choosing it removes the member.
    public let emptyLabel: String?
    public let isRequired: Bool
    public let minimum: Double?
    public let maximum: Double?
    public let minLength: Int?
    public let maxLength: Int?
    /// Enum values with their labels, in schema order (for pickers and multi-pickers).
    public let options: [Option]
    public let defaultValue: JSONValue?
    public let visibleWhen: FormCondition?

    init(pointer: String, schemaID: String, registry: SchemaRegistry) throws {
        let member = try FormField.member(pointer, schemaID: schemaID, registry: registry)
        guard let annotation = member.raw["x-ui"],
              let label = annotation["label"]?.stringValue,
              let control = annotation["control"]?.stringValue.flatMap(Control.init(rawValue:)) else {
            throw FormDescriptorError.invalidAnnotation("\(schemaID) \(pointer)")
        }
        var enumValues: [String] = []
        if case .array(let values)? = member.resolved["enum"] {
            enumValues = values.compactMap { $0.stringValue }
        } else if let items = member.resolved["items"] {
            var itemSchema = items
            if let reference = items["$ref"]?.stringValue,
               let target = registry.resolve(reference, from: member.resolvedID) {
                itemSchema = target.schema
            }
            if case .array(let values)? = itemSchema["enum"] {
                enumValues = values.compactMap { $0.stringValue }
            }
        }
        let labels = annotation["optionLabels"]
        self.pointer = pointer
        self.label = label
        self.control = control
        help = annotation["help"]?.stringValue
        unit = annotation["unit"]?.stringValue
        step = annotation["step"]?.numberValue
        emptyLabel = annotation["emptyLabel"]?.stringValue
        isRequired = member.required
        minimum = member.resolved["minimum"]?.numberValue
        maximum = member.resolved["maximum"]?.numberValue
        minLength = member.resolved["minLength"]?.integerValue.map { Int($0) }
        maxLength = member.resolved["maxLength"]?.integerValue.map { Int($0) }
        options = enumValues.map { value in
            Option(value: value, label: labels?[value]?.stringValue ?? FormField.displayName(value))
        }
        defaultValue = member.raw["default"] ?? member.resolved["default"]
        visibleWhen = try annotation["visibleWhen"].map { try FormCondition($0) }
    }

    public func isVisible(in document: JSONValue) -> Bool {
        control != .hidden && (visibleWhen?.holds(in: document) ?? true)
    }

    static func displayName(_ value: String) -> String {
        value.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private static func member(
        _ pointer: String,
        schemaID: String,
        registry: SchemaRegistry
    ) throws -> (raw: JSONValue, resolved: JSONValue, resolvedID: String, required: Bool) {
        guard var current = registry.schemas[schemaID] else { throw FormDescriptorError.noForm(schemaID) }
        var currentID = schemaID
        var raw = current
        var required = true
        for part in JSONValue.pointerParts(pointer) {
            guard let property = current["properties"]?[part] else {
                throw FormDescriptorError.unresolved("\(schemaID) \(pointer)")
            }
            if case .array(let names)? = current["required"] {
                required = names.contains(.string(part))
            } else {
                required = false
            }
            raw = property
            current = property
            while let reference = current["$ref"]?.stringValue {
                guard let target = registry.resolve(reference, from: currentID) else {
                    throw FormDescriptorError.unresolved(reference)
                }
                current = target.schema
                currentID = target.schemaID
            }
        }
        return (raw: raw, resolved: current, resolvedID: currentID, required: required)
    }
}

/// x-ui's visibleWhen: one comparison with another member of the document.
public struct FormCondition: Equatable, Sendable {
    public enum Test: Equatable, Sendable {
        case equals(JSONValue)
        case notEquals(JSONValue)
        case oneOf([JSONValue])
        case present(Bool)
    }

    public let pointer: String
    public let test: Test

    init(_ value: JSONValue) throws {
        guard let pointer = value["pointer"]?.stringValue else {
            throw FormDescriptorError.invalidAnnotation("visibleWhen")
        }
        self.pointer = pointer
        if let expected = value["equals"] {
            test = .equals(expected)
        } else if let expected = value["notEquals"] {
            test = .notEquals(expected)
        } else if case .array(let values)? = value["in"] {
            test = .oneOf(values)
        } else if let present = value["present"]?.boolValue {
            test = .present(present)
        } else {
            throw FormDescriptorError.invalidAnnotation("visibleWhen \(pointer)")
        }
    }

    public func holds(in document: JSONValue) -> Bool {
        let actual = document.value(at: pointer)
        switch test {
        case .equals(let expected): return actual == expected
        case .notEquals(let expected): return actual != expected
        case .oneOf(let values): return actual.map { values.contains($0) } ?? false
        case .present(let present): return (actual != nil) == present
        }
    }
}

public enum FormDescriptorError: Error, Equatable, Sendable {
    case noForm(String)
    case unresolved(String)
    case invalidAnnotation(String)
}
