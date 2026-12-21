import Foundation
import XUI

extension Codegen {
    public static let libraryDSLPath = "Sources/LibraryXUI/Library.xui.swift"

    /// Keep the editor's changes in the Swift source that art2slop-xui exports
    /// on the next build or watcher restart.
    public func libraryDSL(for document: XUIDocument) throws -> String {
        let model = try XUIModel(schema: schema(), document: document)
        let url = root.appendingPathComponent(Self.libraryDSLPath)
        let source = try? String(contentsOf: url, encoding: .utf8)
        return try LibraryDSLEmitter(model: model, source: source ?? "").file()
    }
}

private extension FieldPath {
    var keyPath: String { expression(on: "\\") }
}

private struct LibraryDSLEmitter {
    let model: XUIModel
    let source: String
    private let literal = SwiftText.stringLiteral

    func file() throws -> String {
        var lines = ["import Art2SlopModel", "import XUI", "", documented("public enum LibraryXUI {")]
        for rule in model.rules {
            lines += [documented(declaration(rule)), ""]
        }
        let names = model.rules.map(identifier).joined(separator: ", ")
        lines.append("    public static let definition = XUIDefinition(schema: \(literal(model.schema.id)), rules: [\(names)]) {")
        for (index, screen) in model.screens.enumerated() {
            if index > 0 { lines.append("") }
            lines.append(documented(try declaration(screen)))
        }
        return (lines + ["    }", "}", ""]).joined(separator: "\n")
    }

    /// Retain comments on unchanged declarations. Examples attached to a
    /// changed rule or layout can describe behavior it no longer has.
    private func documented(_ declaration: String) -> String {
        guard let range = source.range(of: "\n\(declaration)\n", options: .literal) else { return declaration }
        let lines = source[..<range.lowerBound].split(separator: "\n", omittingEmptySubsequences: false)
        let comments = lines.reversed().prefix { $0.drop(while: { $0 == " " }).hasPrefix("//") }
        return comments.reversed().map { $0 + "\n" }.joined() + declaration
    }

    /// Keep the original public names. Other rules are scoped by entity since
    /// the same computed property name may appear on several value types.
    private func identifier(_ rule: ResolvedRule) -> String {
        switch (rule.entity, rule.name) {
        case ("Episode", "code"): return "code"
        case ("Episode", "lengthText"): return "length"
        default: return Naming.lowerFirst(rule.entity) + "_" + rule.name
        }
    }

    private func declaration(_ rule: ResolvedRule) -> String {
        let start = "    public static let \(identifier(rule)) = Rule<\(rule.entity)>."
        switch rule.kind {
        case .template(let text, _):
            return "\(start)template(\(literal(rule.name)), \(literal(text)))"
        case .duration(let path, let unit, let style):
            return """
            \(start)duration(
                    \(literal(rule.name)), of: \(path.keyPath), unit: .\(unit.rawValue), style: .\(style.rawValue)
                )
            """
        }
    }

    private func declaration(_ screen: ResolvedScreen) throws -> String {
        let value = screen.screen
        guard !value.title.contains(where: \.isNewline) else {
            throw SchemaError("Screen \(value.id) needs a single-line title.")
        }
        let arguments = "\(literal(value.id)), title: \(literal(value.title)), of: \(value.entity).self, presentation: .\(value.presentation.rawValue)"
        var lines: [String] = []
        if let destination = screen.destination {
            var push = ".push(\(literal(destination.screen)), items: \(destination.items.keyPath)"
            if let title = destination.title {
                guard !title.isOptional else {
                    throw SchemaError("Screen \(value.id) needs a non-optional destination title field.")
                }
                push += ", title: " + title.keyPath
            }
            lines += ["        Screen(", "            \(arguments),", "            destination: \(push))", "        ) {"]
        } else {
            lines.append("        Screen(\(arguments)) {")
        }
        if let path = screen.artwork { lines.append("            Artwork(\(path.keyPath))") }
        lines.append(try label("Title", screen.title))
        if let subtitle = screen.subtitle { lines.append(try label("Subtitle", subtitle)) }
        if let caption = screen.caption { lines.append(try label("Caption", caption)) }
        return (lines + ["        }"]).joined(separator: "\n")
    }

    private func label(_ name: String, _ text: ResolvedText) throws -> String {
        var arguments: String
        switch text.primary.kind {
        case .field(let path):
            guard path.isOptional || text.fallback == nil else {
                throw SchemaError("The required field \(path.text) cannot have a fallback in \(name).")
            }
            arguments = path.keyPath
        case .rule(let rule):
            arguments = identifier(rule)
        }
        switch text.fallback?.kind {
        case .field(let path): arguments += ", fallback: .field(\(path.keyPath))"
        case .rule(let rule): arguments += ", fallback: .rule(\(identifier(rule)))"
        case nil: break
        }
        return "            \(name)(\(arguments))"
    }
}
