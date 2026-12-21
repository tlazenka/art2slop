import FigExport
import Foundation
import SchemaCodegen
import Art2SlopModel
import XUI

/// Compare the four inputs by content so the editor can detect changes made
/// in another window, including an atomic file replacement.
public struct StudioProject {
    public static let figPath = "Definitions/library.fig"
    public let root: URL
    public let document: XUIDocument
    public let schema: SchemaDocument
    private let inputs: Inputs

    private struct Inputs: Equatable {
        let schema, json, fixture, swift: String

        init(root: URL) throws {
            func read(_ path: String) throws -> String {
                try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            }
            schema = try read(Codegen.schemaPath)
            json = try read(Codegen.xuiPath)
            fixture = try read(Codegen.previewPath)
            swift = try read(Codegen.libraryDSLPath)
        }
    }

    public init(root: URL) throws {
        try self.init(root: root, inputs: Inputs(root: root))
    }

    private init(root: URL, inputs: Inputs) throws {
        self.root = root
        self.inputs = inputs
        schema = try SchemaDocument.parse(inputs.schema)
        document = try JSONDecoder().decode(XUIDocument.self, from: Data(inputs.json.utf8))
        guard !document.screens.isEmpty else { throw SchemaError("There are no screens in library.x-ui.json.") }
        _ = try preview(document)
    }

    /// Poll the files by name as the CLI watcher does. Do not retain descriptors
    /// for old inodes when Xcode, Studio or the CLI replaces a file.
    public func reloadIfChanged() throws -> StudioProject? {
        let next = try Inputs(root: root)
        guard next != inputs else { return nil }
        return try StudioProject(root: root, inputs: next)
    }

    func swiftChanged(since other: StudioProject) -> Bool {
        inputs.swift != other.inputs.swift
    }

    public func preview(_ draft: XUIDocument, locale: Locale = .autoupdatingCurrent) throws -> XUIPreview {
        try XUIPreview(schema: schema, document: draft, fixture: inputs.fixture) { amount, unit, style in
            guard let unit = XUIFormat.DurationUnit(rawValue: unit.rawValue),
                  let style = XUIFormat.DurationStyle(rawValue: style.rawValue) else { return "" }
            return XUIFormat.duration(amount, unit: unit, style: style, locale: locale)
        }
    }

    public func figure(_ draft: XUIDocument) throws -> Data {
        let samples = try preview(draft, locale: Locale(identifier: "en_US"))
        return try FigWriter.export(document: draft, rows: samples.rows.mapValues { rows in
            rows.map { FigRow(title: $0.title ?? "", subtitle: $0.subtitle, caption: $0.caption) }
        })
    }

    /// Generate and validate everything before committing a change. Include the
    /// Swift outputs so Xcode also sees the save without a separate CLI process.
    public func save(_ draft: XUIDocument, replaceCustomDSL: Bool = false) throws {
        let generator = Codegen(root: root)
        let swift = try generator.libraryDSL(for: draft)
        let json = try XUIExport.canonicalJSON(draft)
        var files = try generator.xuiOutputs(for: draft).map { ($0.path, Data($0.contents.utf8)) }
        files.append((Self.figPath, try figure(draft)))
        if draft != document {
            if !replaceCustomDSL, try generator.libraryDSL(for: document) != inputs.swift {
                throw SaveError.customDSL
            }
            files.append((Codegen.libraryDSLPath, Data(swift.utf8)))
            files.append((Codegen.xuiPath, Data(json.utf8)))
        }
        guard try Inputs(root: root) == inputs else { throw SaveError.externalEdit }
        try writeChanges(files)
    }

    public enum SaveError: Error { case customDSL, externalEdit }

    private func writeChanges(_ files: [(String, Data)]) throws {
        let manager = FileManager.default
        var originals: [(URL, Data?)] = []
        do {
            for (path, data) in files {
                let url = root.appendingPathComponent(path)
                let old = manager.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
                guard old != data else { continue }
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                originals.append((url, old))
            }
        } catch {
            for (url, old) in originals.reversed() {
                if let old { try? old.write(to: url, options: .atomic) }
                else { try? manager.removeItem(at: url) }
            }
            throw error
        }
    }
}
