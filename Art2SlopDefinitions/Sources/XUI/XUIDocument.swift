import Foundation

/// An x-ui file: the business rules and screens for one schema. art2slop-xui
/// writes it from the Swift DSL, and art2slop-codegen turns it into Swift.
/// Fields are schema paths such as `details/title`: property names joined by
/// `/`, through properties that refer to one entity.
public struct XUIDocument: Codable, Equatable, Sendable {
    public var version: Int
    /// The `$id` of the schema whose entities these rules and screens use.
    public var schema: String
    public var rules: [XUIRule]
    public var screens: [XUIScreen]

    public init(version: Int = 1, schema: String, rules: [XUIRule], screens: [XUIScreen]) {
        self.version = version
        self.schema = schema
        self.rules = rules
        self.screens = screens
    }
}

/// A business rule: a computed property on an entity's value type. Exactly one
/// of `duration` and `template` is set.
public struct XUIRule: Codable, Equatable, Sendable {
    public var entity: String
    /// The property's name, such as `lengthText`.
    public var name: String
    public var duration: XUIDuration?
    /// Text with `{field}` placeholders, such as `S{seasonNumber}:E{episodeNumber}`.
    public var template: String?

    public init(entity: String, name: String, duration: XUIDuration? = nil, template: String? = nil) {
        self.entity = entity
        self.name = name
        self.duration = duration
        self.template = template
    }
}

/// A number field read as seconds or minutes and formatted as a duration.
public struct XUIDuration: Codable, Equatable, Sendable {
    public enum Unit: String, Codable, Equatable, Sendable {
        case seconds, minutes
    }

    /// `abbreviated` is "1 hr, 5 min", `narrow` "1h 5m", `wide` "1 hour, 5 minutes"
    /// and `clock` "1:05", in English.
    public enum Style: String, Codable, Equatable, Sendable {
        case abbreviated, narrow, wide, clock
    }

    public var field: String
    public var unit: Unit
    public var style: Style

    public init(field: String, unit: Unit, style: Style) {
        self.field = field
        self.unit = unit
        self.style = style
    }
}

/// A field or a rule. Exactly one is set.
public struct XUISource: Codable, Equatable, Sendable {
    public var field: String?
    public var rule: String?

    public init(field: String? = nil, rule: String? = nil) {
        self.field = field
        self.rule = rule
    }
}

/// A label's text: a field or a rule, with what to show when it is absent.
public struct XUIText: Codable, Equatable, Sendable {
    public var field: String?
    public var rule: String?
    public var fallback: XUISource?

    public init(field: String? = nil, rule: String? = nil, fallback: XUISource? = nil) {
        self.field = field
        self.rule = rule
        self.fallback = fallback
    }
}

/// A row: an image and up to three labels.
public struct XUIRow: Codable, Equatable, Sendable {
    /// A URL field.
    public var artwork: String?
    public var title: XUIText
    public var subtitle: XUIText?
    public var caption: XUIText?

    public init(artwork: String? = nil, title: XUIText, subtitle: XUIText? = nil, caption: XUIText? = nil) {
        self.artwork = artwork
        self.title = title
        self.subtitle = subtitle
        self.caption = caption
    }
}

/// Choosing a row pushes another screen with a list the row's value holds.
public struct XUIDestination: Codable, Equatable, Sendable {
    /// The id of the screen to push.
    public var screen: String
    /// A field that lists the pushed screen's entity.
    public var items: String
    /// A string field to title the pushed screen with.
    public var title: String?

    public init(screen: String, items: String, title: String? = nil) {
        self.screen = screen
        self.items = items
        self.title = title
    }
}

public struct XUIScreen: Codable, Equatable, Sendable {
    public enum Presentation: String, Codable, Equatable, Sendable {
        /// A SwiftUI `List` of rows.
        case list
        /// Full-width cards that page horizontally.
        case horizontalPager
    }

    /// A lowerCamelCase name; `library` becomes `LibraryScreen`.
    public var id: String
    public var title: String
    public var entity: String
    public var presentation: Presentation
    public var row: XUIRow
    public var destination: XUIDestination?

    public init(id: String, title: String, entity: String, presentation: Presentation, row: XUIRow, destination: XUIDestination? = nil) {
        self.id = id
        self.title = title
        self.entity = entity
        self.presentation = presentation
        self.row = row
        self.destination = destination
    }
}
