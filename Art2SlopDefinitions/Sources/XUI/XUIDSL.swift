import Foundation

// The Swift DSL for x-ui. Authors write rules and screens with key paths of the
// generated value types, so Xcode completes and checks every field; exporting
// resolves each key path to its schema field and writes an XUIDocument.
//
//     static let length = Rule<Episode>.duration(
//         "lengthText", of: \.duration, unit: .seconds, style: .clock)
//
//     static let definition = XUIDefinition(schema: "urn:tvblaster:library:1", rules: [length]) {
//         Screen("episodes", title: "Episodes", of: Episode.self, presentation: .list) {
//             Artwork(\.artworkUrl)
//             Title(\.details?.title)
//             Subtitle(length)
//         }
//     }

/// Resolves a key path the DSL used to its schema field, such as `details/title`.
/// art2slop-codegen generates one for each schema's value types.
public typealias XUIPathResolver = (AnyKeyPath) -> String?

public struct XUIError: Error, CustomStringConvertible, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// The entity name of a value type: its Swift name.
func entityName<Root>(_ type: Root.Type) -> String {
    String(describing: type)
}

func resolve<Root>(_ keyPath: AnyKeyPath, of type: Root.Type, _ paths: XUIPathResolver) throws -> String {
    guard let path = paths(keyPath) else {
        throw XUIError("A key path of \(entityName(type)) is not one of the schema's fields. After changing the schema, regenerate so the DSL sees its fields.")
    }
    return path
}

// MARK: Rules

/// A business rule, type-erased for a document's list of rules.
public protocol XUIRuleDefinition {
    func rule(paths: XUIPathResolver) throws -> XUIRule
}

/// A business rule on `Root`: the generator adds it to the value type as a
/// computed property named `name`.
public struct Rule<Root>: XUIRuleDefinition {
    public let name: String
    let make: (XUIPathResolver) throws -> XUIRule

    public func rule(paths: XUIPathResolver) throws -> XUIRule {
        try make(paths)
    }

    /// A number of seconds or minutes, formatted as a duration.
    public static func duration(_ name: String, of keyPath: KeyPath<Root, Int>, unit: XUIDuration.Unit, style: XUIDuration.Style) -> Rule {
        durationRule(name, keyPath, unit: unit, style: style)
    }

    public static func duration(_ name: String, of keyPath: KeyPath<Root, Int?>, unit: XUIDuration.Unit, style: XUIDuration.Style) -> Rule {
        durationRule(name, keyPath, unit: unit, style: style)
    }

    public static func duration(_ name: String, of keyPath: KeyPath<Root, Double>, unit: XUIDuration.Unit, style: XUIDuration.Style) -> Rule {
        durationRule(name, keyPath, unit: unit, style: style)
    }

    public static func duration(_ name: String, of keyPath: KeyPath<Root, Double?>, unit: XUIDuration.Unit, style: XUIDuration.Style) -> Rule {
        durationRule(name, keyPath, unit: unit, style: style)
    }

    /// Text with `{field}` placeholders, such as `S{seasonNumber}:E{episodeNumber}`.
    /// The generator checks each placeholder against the schema.
    public static func template(_ name: String, _ template: String) -> Rule {
        Rule(name: name) { _ in
            XUIRule(entity: entityName(Root.self), name: name, template: template)
        }
    }

    static func durationRule(_ name: String, _ keyPath: AnyKeyPath, unit: XUIDuration.Unit, style: XUIDuration.Style) -> Rule {
        Rule(name: name) { paths in
            let field = try resolve(keyPath, of: Root.self, paths)
            return XUIRule(entity: entityName(Root.self), name: name,
                           duration: XUIDuration(field: field, unit: unit, style: style))
        }
    }
}

// MARK: Rows

/// What a label shows: a String field of the value, or a rule.
public struct LabelText<Root> {
    let rules: [Rule<Root>]
    let make: (XUIPathResolver) throws -> XUISource

    public static func field(_ keyPath: KeyPath<Root, String>) -> LabelText {
        fieldText(keyPath)
    }

    public static func field(_ keyPath: KeyPath<Root, String?>) -> LabelText {
        fieldText(keyPath)
    }

    public static func rule(_ rule: Rule<Root>) -> LabelText {
        LabelText(rules: [rule]) { _ in XUISource(rule: rule.name) }
    }

    static func fieldText(_ keyPath: AnyKeyPath) -> LabelText {
        LabelText(rules: []) { paths in
            let field = try resolve(keyPath, of: Root.self, paths)
            return XUISource(field: field)
        }
    }
}

/// One part of a row, as the row builder collects it.
public struct RowPart<Root> {
    enum Slot: String {
        case artwork, title, subtitle, caption
    }

    let slot: Slot
    let artwork: AnyKeyPath?
    let text: LabelText<Root>?
    let fallback: LabelText<Root>?

    static func label(_ slot: Slot, _ text: LabelText<Root>, fallback: LabelText<Root>?) -> RowPart {
        RowPart(slot: slot, artwork: nil, text: text, fallback: fallback)
    }

    var rules: [Rule<Root>] {
        (text?.rules ?? []) + (fallback?.rules ?? [])
    }
}

/// The row's image: a URL field.
public struct Artwork<Root> {
    let part: RowPart<Root>

    public init(_ keyPath: KeyPath<Root, URL?>) {
        part = RowPart(slot: .artwork, artwork: keyPath, text: nil, fallback: nil)
    }

    public init(_ keyPath: KeyPath<Root, URL>) {
        part = RowPart(slot: .artwork, artwork: keyPath, text: nil, fallback: nil)
    }
}

/// The row's first label.
public struct Title<Root> {
    let part: RowPart<Root>

    public init(_ keyPath: KeyPath<Root, String>) {
        part = .label(.title, .field(keyPath), fallback: nil)
    }

    public init(_ keyPath: KeyPath<Root, String?>, fallback: LabelText<Root>? = nil) {
        part = .label(.title, .field(keyPath), fallback: fallback)
    }

    public init(_ rule: Rule<Root>, fallback: LabelText<Root>? = nil) {
        part = .label(.title, .rule(rule), fallback: fallback)
    }
}

/// The row's second label.
public struct Subtitle<Root> {
    let part: RowPart<Root>

    public init(_ keyPath: KeyPath<Root, String>) {
        part = .label(.subtitle, .field(keyPath), fallback: nil)
    }

    public init(_ keyPath: KeyPath<Root, String?>, fallback: LabelText<Root>? = nil) {
        part = .label(.subtitle, .field(keyPath), fallback: fallback)
    }

    public init(_ rule: Rule<Root>, fallback: LabelText<Root>? = nil) {
        part = .label(.subtitle, .rule(rule), fallback: fallback)
    }
}

/// The row's third label.
public struct Caption<Root> {
    let part: RowPart<Root>

    public init(_ keyPath: KeyPath<Root, String>) {
        part = .label(.caption, .field(keyPath), fallback: nil)
    }

    public init(_ keyPath: KeyPath<Root, String?>, fallback: LabelText<Root>? = nil) {
        part = .label(.caption, .field(keyPath), fallback: fallback)
    }

    public init(_ rule: Rule<Root>, fallback: LabelText<Root>? = nil) {
        part = .label(.caption, .rule(rule), fallback: fallback)
    }
}

@resultBuilder
public enum RowBuilder<Root> {
    public static func buildExpression(_ artwork: Artwork<Root>) -> RowPart<Root> { artwork.part }
    public static func buildExpression(_ title: Title<Root>) -> RowPart<Root> { title.part }
    public static func buildExpression(_ subtitle: Subtitle<Root>) -> RowPart<Root> { subtitle.part }
    public static func buildExpression(_ caption: Caption<Root>) -> RowPart<Root> { caption.part }
    public static func buildBlock(_ parts: RowPart<Root>...) -> [RowPart<Root>] { parts }
}

// MARK: Screens

/// Choosing a row pushes the screen `screen` with the list at `items`, titled by `title`.
public struct Destination<Root> {
    let screen: String
    let items: AnyKeyPath
    let title: AnyKeyPath?

    public static func push<Child>(_ screen: String, items: KeyPath<Root, [Child]>, title: KeyPath<Root, String>? = nil) -> Destination {
        Destination(screen: screen, items: items, title: title)
    }
}

/// A screen, type-erased for a document's list of screens.
public protocol XUIScreenDefinition {
    func screen(paths: XUIPathResolver) throws -> XUIScreen
    var rules: [any XUIRuleDefinition] { get }
}

/// A screen that shows a list of `Root` values, each as a row.
public struct Screen<Root>: XUIScreenDefinition {
    let id: String
    let title: String
    let presentation: XUIScreen.Presentation
    let destination: Destination<Root>?
    let parts: [RowPart<Root>]

    public init(
        _ id: String,
        title: String,
        of entity: Root.Type,
        presentation: XUIScreen.Presentation,
        destination: Destination<Root>? = nil,
        @RowBuilder<Root> row: () -> [RowPart<Root>]
    ) {
        self.id = id
        self.title = title
        self.presentation = presentation
        self.destination = destination
        self.parts = row()
    }

    public var rules: [any XUIRuleDefinition] {
        var result: [any XUIRuleDefinition] = []
        for part in parts {
            for rule in part.rules {
                result.append(rule)
            }
        }
        return result
    }

    public func screen(paths: XUIPathResolver) throws -> XUIScreen {
        var artwork: String?
        var labels: [RowPart<Root>.Slot: XUIText] = [:]
        for part in parts {
            if part.slot == .artwork {
                guard artwork == nil, let keyPath = part.artwork else {
                    throw XUIError("Screen \(id) has more than one Artwork.")
                }
                artwork = try resolve(keyPath, of: Root.self, paths)
                continue
            }
            guard labels[part.slot] == nil, let text = part.text else {
                throw XUIError("Screen \(id) has more than one \(part.slot.rawValue).")
            }
            let source = try text.make(paths)
            let fallback = try part.fallback?.make(paths)
            labels[part.slot] = XUIText(field: source.field, rule: source.rule, fallback: fallback)
        }
        guard let rowTitle = labels[.title] else {
            throw XUIError("Screen \(id) needs a Title.")
        }
        var pushed: XUIDestination?
        if let destination {
            let items = try resolve(destination.items, of: Root.self, paths)
            let pushedTitle = try destination.title.map { try resolve($0, of: Root.self, paths) }
            pushed = XUIDestination(screen: destination.screen, items: items, title: pushedTitle)
        }
        return XUIScreen(
            id: id,
            title: title,
            entity: entityName(Root.self),
            presentation: presentation,
            row: XUIRow(artwork: artwork, title: rowTitle, subtitle: labels[.subtitle], caption: labels[.caption]),
            destination: pushed
        )
    }
}

@resultBuilder
public enum ScreenBuilder {
    public static func buildExpression<Root>(_ screen: Screen<Root>) -> any XUIScreenDefinition { screen }
    public static func buildBlock(_ screens: (any XUIScreenDefinition)...) -> [any XUIScreenDefinition] { screens }
}

/// The rules and screens for one schema, as written in Swift.
public struct XUIDefinition {
    public let schema: String
    let rules: [any XUIRuleDefinition]
    let screens: [any XUIScreenDefinition]

    /// `rules` come first in the document, in order; rules that screens use are
    /// added after them, once each.
    public init(schema: String, rules: [any XUIRuleDefinition] = [], @ScreenBuilder screens: () -> [any XUIScreenDefinition]) {
        self.schema = schema
        self.rules = rules
        self.screens = screens()
    }

    /// Resolves every key path with `paths` into the x-ui document.
    public func document(paths: XUIPathResolver) throws -> XUIDocument {
        var resolved: [XUIRule] = []
        let used = screens.flatMap { $0.rules }
        for definition in rules + used {
            let rule = try definition.rule(paths: paths)
            if let existing = resolved.first(where: { $0.entity == rule.entity && $0.name == rule.name }) {
                guard existing == rule else {
                    throw XUIError("Two different rules are named \(rule.entity).\(rule.name).")
                }
                continue
            }
            resolved.append(rule)
        }
        let documentScreens = try screens.map { try $0.screen(paths: paths) }
        return XUIDocument(schema: schema, rules: resolved, screens: documentScreens)
    }
}
