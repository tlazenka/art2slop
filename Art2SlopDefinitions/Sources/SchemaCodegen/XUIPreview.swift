import Foundation
import XUI

/// The same sample values and bindings as a generated preview, resolved
/// without compiling the screens on every change in the editor.
public struct XUIPreviewRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public let artwork: URL?
    public let title: String?
    public let subtitle: String?
    public let caption: String?
    public let rules: [String: String]
    public let destinationTitle: String?
}

public struct XUIPreview: Equatable, Sendable {
    /// The rows Xcode previews for each screen.
    public let rows: [String: [XUIPreviewRow]]
    /// The rows reached by choosing a particular row on a parent screen.
    public let destinations: [String: [[XUIPreviewRow]]]

    public init(schema: SchemaDocument, document: XUIDocument, fixture: String,
                formatDuration: (Double, XUIDuration.Unit, XUIDuration.Style) -> String) throws {
        let model = try XUIModel(schema: schema, document: document)
        let samples = try PreviewDataEmitter.readSamples(fixture, schema: schema, previewPath: Codegen.previewPath)

        // Like PreviewsEmitter, preview a child with the first parent's items.
        func items(for screen: ResolvedScreen, depth: Int = 0) -> [JSONValue] {
            if depth < model.screens.count, let parent = model.parent(of: screen), let destination = parent.destination {
                let first = items(for: parent, depth: depth + 1).first
                return first?[destination.items.leaf.name]?.array ?? []
            }
            return samples.first { $0.entity.name == screen.entity.name }?.values ?? []
        }

        func render(_ values: [JSONValue], on screen: ResolvedScreen) throws -> [XUIPreviewRow] {
            let rules = model.rules.filter { $0.entity == screen.entity.name }
            let target = model.screens.first { $0.screen.id == screen.destination?.screen }
            return try values.enumerated().map { index, item in
                var results: [String: String] = [:]
                for rule in rules {
                    results[rule.name] = try rule.preview(item, formatDuration: formatDuration)
                }

                func source(_ source: ResolvedSource) -> String? {
                    switch source.kind {
                    case .field(let path): return path.value(in: item)?.string
                    case .rule(let rule): return results[rule.name]
                    }
                }

                func label(_ text: ResolvedText?) -> String? {
                    guard let text else { return nil }
                    return source(text.primary) ?? text.fallback.flatMap(source)
                }

                return XUIPreviewRow(
                    id: index,
                    artwork: screen.artwork?.value(in: item)?.string.flatMap { URL(string: $0) },
                    title: label(screen.title), subtitle: label(screen.subtitle), caption: label(screen.caption),
                    rules: results,
                    destinationTitle: screen.destination?.title?.value(in: item)?.string ?? target?.screen.title
                )
            }
        }

        var rows: [String: [XUIPreviewRow]] = [:]
        var destinations: [String: [[XUIPreviewRow]]] = [:]
        for screen in model.screens {
            let values = items(for: screen)
            rows[screen.screen.id] = try render(values, on: screen)
            if let destination = screen.destination, let target = model.screens.first(where: { $0.screen.id == destination.screen }) {
                destinations[screen.screen.id] = try values.map { item in
                    try render(item[destination.items.leaf.name]?.array ?? [], on: target)
                }
            }
        }
        self.rows = rows
        self.destinations = destinations
    }
}

private extension FieldPath {
    func value(in item: JSONValue) -> JSONValue? {
        var value = item
        for step in steps {
            guard let next = value[step.name] ?? step.defaultValue, next != .null else { return nil }
            value = next
        }
        return value
    }

    /// Match interpolation of the generated value type, including Double defaults.
    func interpolated(in item: JSONValue) -> String {
        guard let value = value(in: item) else { return "" }
        switch leaf.kind {
        case .scalar(.number): return value.number.flatMap(Double.init).map { String($0) } ?? ""
        case .scalar(.boolean): return value.bool == true ? "true" : "false"
        case .scalar(.date): return value.string.flatMap(PreviewDataEmitter.isoDate)?.description ?? ""
        case .scalar(.uuid): return value.string.flatMap(UUID.init(uuidString:))?.uuidString ?? ""
        case .scalar(.url): return value.string.flatMap { URL(string: $0) }?.absoluteString ?? ""
        default: return value.string ?? value.number ?? ""
        }
    }
}

private extension ResolvedRule {
    func preview(_ item: JSONValue,
                 formatDuration: (Double, XUIDuration.Unit, XUIDuration.Style) -> String) throws -> String? {
        switch kind {
        case .duration(let path, let unit, let style):
            guard let text = path.value(in: item)?.number else { return nil }
            // Duration.seconds traps if its argument cannot fit into Int64 seconds.
            guard let amount = Double(text), abs(amount * (unit == .minutes ? 60 : 1)) < Double(Int64.max) else {
                throw SchemaError("\(Codegen.previewPath): \(entity).\(path.text) is out of range for a duration.")
            }
            return formatDuration(amount, unit, style)
        case .template(_, let parts):
            return parts.map { part in
                switch part {
                case .text(let text): return text
                case .field(let path): return path.interpolated(in: item)
                }
            }.joined()
        }
    }
}
