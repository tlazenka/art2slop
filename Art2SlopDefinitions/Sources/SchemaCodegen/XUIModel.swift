import Foundation
import XUI

/// A schema field path, such as `details/title`, resolved against an entity.
struct FieldPath: Equatable {
    let text: String
    /// The properties it passes through, ending with the one it names.
    let steps: [Property]

    var leaf: Property { steps[steps.count - 1] }

    /// Optional when any step is.
    var isOptional: Bool { steps.contains { $0.isOptional } }

    /// The Swift expression on a value, such as `item.details?.title`.
    func expression(on base: String) -> String {
        var result = base
        var afterOptional = false
        for step in steps {
            result += (afterOptional ? "?." : ".") + step.name
            if step.isOptional {
                afterOptional = true
            }
        }
        return result
    }
}

enum TemplatePart: Equatable {
    case text(String)
    case field(FieldPath)
}

struct ResolvedRule: Equatable {
    enum Kind: Equatable {
        case duration(FieldPath, XUIDuration.Unit, XUIDuration.Style)
        case template(String, [TemplatePart])
    }

    let entity: String
    let name: String
    let kind: Kind

    var isOptional: Bool {
        if case .duration(let path, _, _) = kind { return path.isOptional }
        return false
    }
}

/// A field or a rule that a label shows.
struct ResolvedSource: Equatable {
    enum Kind: Equatable {
        case field(FieldPath)
        case rule(ResolvedRule)
    }

    let kind: Kind

    var isOptional: Bool {
        switch kind {
        case .field(let path): return path.isOptional
        case .rule(let rule): return rule.isOptional
        }
    }

    func expression(on base: String) -> String {
        switch kind {
        case .field(let path): return path.expression(on: base)
        case .rule(let rule): return "\(base).\(rule.name)"
        }
    }
}

struct ResolvedText: Equatable {
    let primary: ResolvedSource
    let fallback: ResolvedSource?

    /// The label's text, falling back when the primary source is nil.
    func expression(on base: String) -> String {
        guard let fallback, primary.isOptional else { return primary.expression(on: base) }
        return primary.expression(on: base) + " ?? " + fallback.expression(on: base)
    }
}

struct ResolvedDestination: Equatable {
    let screen: String
    let items: FieldPath
    let title: FieldPath?
}

struct ResolvedScreen: Equatable {
    let screen: XUIScreen
    let entity: Entity
    let artwork: FieldPath?
    let title: ResolvedText
    let subtitle: ResolvedText?
    let caption: ResolvedText?
    let destination: ResolvedDestination?

    /// `library` is `LibraryScreen`.
    var typeName: String { Self.typeName(screen.id) }

    static func typeName(_ id: String) -> String {
        Naming.upperFirst(id) + "Screen"
    }
}

/// An x-ui document checked against its schema: every field, rule and screen
/// it names exists and has a type the generated Swift can use.
struct XUIModel: Equatable {
    let schema: SchemaDocument
    let rules: [ResolvedRule]
    let screens: [ResolvedScreen]

    init(schema: SchemaDocument, document: XUIDocument) throws {
        self.schema = schema
        guard document.version == 1 else {
            throw SchemaError("x-ui: version \(document.version) is not supported; art2slop-codegen reads version 1.")
        }
        guard document.schema == schema.id else {
            throw SchemaError("x-ui: schema is \(document.schema), but the schema's $id is \(schema.id).")
        }
        var rules: [ResolvedRule] = []
        for (index, rule) in document.rules.enumerated() {
            let resolved = try Self.rule(rule, at: "x-ui rules[\(index)]", schema: schema)
            guard !rules.contains(where: { $0.entity == resolved.entity && $0.name == resolved.name }) else {
                throw SchemaError("x-ui rules[\(index)]: \(rule.entity) already has a rule named \(rule.name).")
            }
            rules.append(resolved)
        }
        self.rules = rules

        let ids = document.screens.map(\.id)
        var screens: [ResolvedScreen] = []
        for (index, screen) in document.screens.enumerated() {
            let at = "x-ui screens[\(index)] (\(screen.id))"
            guard Naming.isPropertyName(screen.id), Naming.isTypeName(ResolvedScreen.typeName(screen.id)) else {
                throw SchemaError("\(at): a screen id must be a lowerCamelCase Swift name.")
            }
            guard ids.filter({ $0 == screen.id }).count == 1 else {
                throw SchemaError("\(at): another screen has the same id.")
            }
            screens.append(try Self.screen(screen, at: at, schema: schema, rules: rules, ids: ids))
        }
        for screen in screens {
            guard let destination = screen.destination else { continue }
            let target = screens.first { $0.screen.id == destination.screen }
            guard let target, target.entity.name == destination.items.leaf.target else {
                throw SchemaError("x-ui screen \(screen.screen.id): its destination \(destination.screen) must be a screen of \(destination.items.leaf.target ?? "the items' entity").")
            }
        }
        self.screens = screens
    }

    /// The screens no other screen pushes, which an app or a preview shows first.
    var rootScreens: [ResolvedScreen] {
        screens.filter { screen in !screens.contains { $0.destination?.screen == screen.screen.id } }
    }

    /// The screen whose destination is `screen`, if any.
    func parent(of screen: ResolvedScreen) -> ResolvedScreen? {
        screens.first { $0.destination?.screen == screen.screen.id }
    }

    static func entity(_ name: String, at: String, schema: SchemaDocument) throws -> Entity {
        guard let entity = schema.entity(named: name) else {
            throw SchemaError("\(at): \(name) is not an entity of the schema.")
        }
        return entity
    }

    /// Resolves `text` against `entity`, through properties that refer to one entity.
    static func path(_ text: String, in entity: Entity, at: String, schema: SchemaDocument) throws -> FieldPath {
        var current = entity
        var steps: [Property] = []
        let names = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for (index, name) in names.enumerated() {
            guard let property = current.properties.first(where: { $0.name == name }) else {
                throw SchemaError("\(at): \(text) is not a field of \(entity.name); \(current.name) has no \(name).")
            }
            steps.append(property)
            guard index < names.count - 1 else { break }
            guard case .toOne(let target, _) = property.kind, let next = schema.entity(named: target) else {
                throw SchemaError("\(at): \(text) can only pass through a property that refers to one entity.")
            }
            current = next
        }
        return FieldPath(text: text, steps: steps)
    }

    static func rule(_ rule: XUIRule, at: String, schema: SchemaDocument) throws -> ResolvedRule {
        let entity = try Self.entity(rule.entity, at: at, schema: schema)
        guard Naming.isPropertyName(rule.name), rule.name != "id" else {
            throw SchemaError("\(at): \(rule.name) must be a lowerCamelCase Swift name that the generated code does not use.")
        }
        guard !entity.properties.contains(where: { $0.name == rule.name }) else {
            throw SchemaError("\(at): \(entity.name) already has a property named \(rule.name).")
        }
        switch (rule.duration, rule.template) {
        case (let duration?, nil):
            let path = try Self.path(duration.field, in: entity, at: at, schema: schema)
            guard case .scalar(let type) = path.leaf.kind, type == .integer || type == .number else {
                throw SchemaError("\(at): a duration needs an integer or number field; \(duration.field) is not one.")
            }
            return ResolvedRule(entity: entity.name, name: rule.name, kind: .duration(path, duration.unit, duration.style))
        case (nil, let template?):
            let parts = try templateParts(template, in: entity, at: at, schema: schema)
            return ResolvedRule(entity: entity.name, name: rule.name, kind: .template(template, parts))
        default:
            throw SchemaError("\(at): a rule needs exactly one of duration and template.")
        }
    }

    /// Splits `S{seasonNumber}:E{episodeNumber}` into text and fields. Each
    /// field must be a non-optional scalar, so the text is never partial.
    static func templateParts(_ template: String, in entity: Entity, at: String, schema: SchemaDocument) throws -> [TemplatePart] {
        var parts: [TemplatePart] = []
        var literal = ""
        var field: String?
        for character in template {
            if var name = field {
                if character == "}" {
                    let path = try Self.path(name, in: entity, at: at, schema: schema)
                    guard case .scalar = path.leaf.kind, !path.isOptional else {
                        throw SchemaError("\(at): template field \(name) must be a non-optional string, number or boolean.")
                    }
                    parts.append(.field(path))
                    field = nil
                } else if character == "{" {
                    throw SchemaError("\(at): a template placeholder cannot contain {.")
                } else {
                    name.append(character)
                    field = name
                }
            } else if character == "{" {
                if !literal.isEmpty {
                    parts.append(.text(literal))
                    literal = ""
                }
                field = ""
            } else if character == "}" {
                throw SchemaError("\(at): a template has a } without its {.")
            } else {
                literal.append(character)
            }
        }
        guard field == nil else { throw SchemaError("\(at): a template placeholder is not closed with }.") }
        if !literal.isEmpty {
            parts.append(.text(literal))
        }
        return parts
    }

    static func source(_ field: String?, _ rule: String?, entity: Entity, at: String, schema: SchemaDocument,
                       rules: [ResolvedRule]) throws -> ResolvedSource {
        switch (field, rule) {
        case (let field?, nil):
            let path = try Self.path(field, in: entity, at: at, schema: schema)
            guard case .scalar(.string) = path.leaf.kind else {
                throw SchemaError("\(at): \(field) is not a string field; show other values through a rule.")
            }
            return ResolvedSource(kind: .field(path))
        case (nil, let name?):
            guard let resolved = rules.first(where: { $0.entity == entity.name && $0.name == name }) else {
                throw SchemaError("\(at): \(entity.name) has no rule named \(name).")
            }
            return ResolvedSource(kind: .rule(resolved))
        default:
            throw SchemaError("\(at): a label needs exactly one of field and rule.")
        }
    }

    static func text(_ text: XUIText?, entity: Entity, at: String, schema: SchemaDocument, rules: [ResolvedRule]) throws -> ResolvedText? {
        guard let text else { return nil }
        let primary = try source(text.field, text.rule, entity: entity, at: at, schema: schema, rules: rules)
        let fallback = try text.fallback.map {
            try source($0.field, $0.rule, entity: entity, at: "\(at) fallback", schema: schema, rules: rules)
        }
        return ResolvedText(primary: primary, fallback: fallback)
    }

    static func screen(_ screen: XUIScreen, at: String, schema: SchemaDocument, rules: [ResolvedRule], ids: [String]) throws -> ResolvedScreen {
        let entity = try Self.entity(screen.entity, at: at, schema: schema)
        guard entity.key != nil else {
            throw SchemaError("\(at): \(entity.name) needs an x-unique property to be listed, so each row has an identity.")
        }
        var artwork: FieldPath?
        if let field = screen.row.artwork {
            let path = try Self.path(field, in: entity, at: "\(at) artwork", schema: schema)
            guard case .scalar(.url) = path.leaf.kind else {
                throw SchemaError("\(at) artwork: \(field) is not a uri field.")
            }
            artwork = path
        }
        guard let title = try text(screen.row.title, entity: entity, at: "\(at) title", schema: schema, rules: rules) else {
            throw SchemaError("\(at): a row needs a title.")
        }
        var destination: ResolvedDestination?
        if let pushed = screen.destination {
            guard ids.contains(pushed.screen), pushed.screen != screen.id else {
                throw SchemaError("\(at): its destination \(pushed.screen) is not another screen.")
            }
            let items = try Self.path(pushed.items, in: entity, at: "\(at) destination", schema: schema)
            guard items.steps.count == 1, case .toMany = items.leaf.kind else {
                throw SchemaError("\(at) destination: items must be a property of \(entity.name) that lists entities.")
            }
            var pushedTitle: FieldPath?
            if let field = pushed.title {
                let path = try Self.path(field, in: entity, at: "\(at) destination title", schema: schema)
                guard case .scalar(.string) = path.leaf.kind else {
                    throw SchemaError("\(at) destination title: \(field) is not a string field.")
                }
                pushedTitle = path
            }
            destination = ResolvedDestination(screen: pushed.screen, items: items, title: pushedTitle)
        }
        return ResolvedScreen(
            screen: screen,
            entity: entity,
            artwork: artwork,
            title: title,
            subtitle: try text(screen.row.subtitle, entity: entity, at: "\(at) subtitle", schema: schema, rules: rules),
            caption: try text(screen.row.caption, entity: entity, at: "\(at) caption", schema: schema, rules: rules),
            destination: destination
        )
    }
}

/// Writes x-ui documents in the stable JSON form that is checked in.
public enum XUIExport {
    public static func canonicalJSON(_ document: XUIDocument) throws -> String {
        let data = try JSONEncoder().encode(document)
        return try JSONValue.parse(String(decoding: data, as: UTF8.self)).canonicalText()
    }
}
