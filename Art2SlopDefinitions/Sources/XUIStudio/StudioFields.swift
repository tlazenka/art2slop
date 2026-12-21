import SchemaCodegen
import XUI

/// Only offer paths the typed Swift DSL can express. Like the generated
/// LibraryPaths table, follow at most two to-one links, skipping cycles.
public struct StudioFields {
    public private(set) var strings: [String] = []
    public private(set) var requiredStrings: [String] = []
    public private(set) var numbers: [String] = []
    public private(set) var artwork: [String] = []
    public private(set) var placeholders: [String] = []
    public private(set) var destinations: [XUIDestination] = []

    public init(schema: SchemaDocument, screen: XUIScreen, screens: [XUIScreen]) {
        func visit(_ name: String, prefix: String, optional: Bool, parents: [String]) {
            guard parents.count <= 2, !parents.contains(name), let entity = schema.entity(named: name) else { return }
            for property in entity.properties {
                let path = prefix + property.name
                let nullable = optional || property.isOptional
                switch property.kind {
                case .scalar(let type):
                    if !nullable { placeholders.append(path) }
                    switch type {
                    case .string:
                        strings.append(path)
                        if !nullable { requiredStrings.append(path) }
                    case .integer, .number: numbers.append(path)
                    case .url: artwork.append(path)
                    default: break
                    }
                case .toOne(let target, _):
                    visit(target, prefix: path + "/", optional: nullable, parents: parents + [name])
                case .toMany(let target, _) where parents.isEmpty:
                    for other in screens where other.entity == target && other.id != screen.id {
                        destinations.append(XUIDestination(screen: other.id, items: path))
                    }
                default: break
                }
            }
        }
        visit(screen.entity, prefix: "", optional: false, parents: [])
    }
}
