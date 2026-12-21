import Foundation
import XUI

/// A file the generator writes, relative to the Art2SlopDefinitions directory.
public struct GeneratedFile: Equatable, Sendable {
    public let path: String
    public let contents: String

    public init(path: String, contents: String) {
        self.path = path
        self.contents = contents
    }
}

/// Reads the definitions in an Art2SlopDefinitions directory and produces the
/// Swift generated from them.
public struct Codegen: Sendable {
    /// The library's data model, written by hand and only read by the tooling.
    public static let schemaPath = "Definitions/library.schema.json"
    /// Business rules and screens, exported from the DSL in Sources/LibraryXUI.
    public static let xuiPath = "Definitions/library.x-ui.json"
    /// Sample values for the screens' previews.
    public static let previewPath = "Definitions/Previews/library.preview.json"
    /// The data dictionary for events sent to the local analytics log.
    public static let trackingPath = "Definitions/analytics.csv"

    /// Codable values, SwiftData models, rules and tracking events.
    public static let modelDirectory = "Sources/Art2SlopModel/Generated"
    /// The key paths the DSL resolves fields with.
    public static let dslDirectory = "Sources/LibraryXUI/Generated"
    /// SwiftUI screens, their preview data and their previews.
    public static let screenDirectory = "Sources/Art2SlopScreens/Generated"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func schema() throws -> SchemaDocument {
        guard let text = read(Self.schemaPath) else {
            throw SchemaError("Cannot read \(Self.schemaPath) in \(root.path).")
        }
        do {
            return try SchemaDocument.parse(text)
        } catch let error as SchemaError {
            throw SchemaError("\(Self.schemaPath): \(error.message)")
        }
    }

    /// The x-ui document, or nil before the DSL has been exported.
    public func xui() throws -> XUIDocument? {
        guard let text = read(Self.xuiPath) else { return nil }
        do {
            return try JSONDecoder().decode(XUIDocument.self, from: Data(text.utf8))
        } catch {
            throw SchemaError("\(Self.xuiPath) is not an x-ui document: \(error)")
        }
    }

    /// Checks an x-ui document against the schema.
    public func validate(_ document: XUIDocument) throws {
        _ = try XUIModel(schema: schema(), document: document)
    }

    /// What the schema alone produces: the values and models, and the key
    /// paths the DSL needs before it can be exported.
    public func schemaOutputs() throws -> [GeneratedFile] {
        let schema = try self.schema()
        return [
            GeneratedFile(
                path: "\(Self.modelDirectory)/\(schema.name)Values.generated.swift",
                contents: ValueEmitter(schema: schema, schemaPath: Self.schemaPath).file()
            ),
            GeneratedFile(
                path: "\(Self.modelDirectory)/\(schema.name)Models.generated.swift",
                contents: ModelEmitter(schema: schema, schemaPath: Self.schemaPath).file()
            ),
            GeneratedFile(
                path: "\(Self.dslDirectory)/\(schema.name)Paths.generated.swift",
                contents: PathsEmitter(schema: schema, schemaPath: Self.schemaPath).file()
            ),
        ]
    }

    /// What the x-ui file adds: rules, screens, preview data and previews.
    /// Empty until the DSL has been exported.
    public func xuiOutputs() throws -> [GeneratedFile] {
        guard let document = try xui() else { return [] }
        return try xuiOutputs(for: document)
    }

    /// Prepare the same outputs for an editor draft before writing any files.
    public func xuiOutputs(for document: XUIDocument) throws -> [GeneratedFile] {
        let schema = try self.schema()
        let model: XUIModel
        do {
            model = try XUIModel(schema: schema, document: document)
        } catch let error as SchemaError {
            throw SchemaError("\(Self.xuiPath): \(error.message)")
        }
        let fixture = read(Self.previewPath)
        let samples = try PreviewDataEmitter.readSamples(fixture, schema: schema, previewPath: Self.previewPath)
        let sources = fixture == nil ? [Self.xuiPath] : [Self.xuiPath, Self.previewPath]
        return [
            GeneratedFile(
                path: "\(Self.modelDirectory)/\(schema.name)Rules.generated.swift",
                contents: RulesEmitter(model: model, xuiPath: Self.xuiPath).file()
            ),
            GeneratedFile(
                path: "\(Self.screenDirectory)/\(schema.name)Screens.generated.swift",
                contents: ScreensEmitter(model: model, xuiPath: Self.xuiPath).file()
            ),
            GeneratedFile(
                path: "\(Self.screenDirectory)/\(schema.name)PreviewData.generated.swift",
                contents: PreviewDataEmitter(schema: schema, samples: samples, previewPath: Self.previewPath).file()
            ),
            GeneratedFile(
                path: "\(Self.screenDirectory)/\(schema.name)Previews.generated.swift",
                contents: PreviewsEmitter(model: model, samples: samples.map { $0.entity.name }, sourcePaths: sources).file()
            ),
        ]
    }

    private func trackingOutput() throws -> GeneratedFile {
        guard let text = read(Self.trackingPath) else {
            throw SchemaError("Cannot read \(Self.trackingPath) in \(root.path).")
        }
        do {
            let dictionary = try TrackingDictionary(text)
            return GeneratedFile(
                path: "\(Self.modelDirectory)/TrackingEvent.generated.swift",
                contents: TrackingEmitter(dictionary: dictionary, path: Self.trackingPath).file()
            )
        } catch let error as SchemaError {
            throw SchemaError("\(Self.trackingPath): \(error.message)")
        }
    }

    public func outputs() throws -> [GeneratedFile] {
        try schemaOutputs() + xuiOutputs() + [trackingOutput()]
    }

    /// The outputs whose file is missing or differs from what the generator writes.
    public func stalePaths() throws -> [String] {
        try outputs().filter { current($0) != $0.contents }.map(\.path)
    }

    /// Writes each output whose file differs and returns their paths. Files
    /// that are already current are not touched, so Xcode does not rebuild
    /// them. The schema's outputs are written even when the x-ui file no
    /// longer matches the schema, so the DSL can be fixed against the new fields.
    @discardableResult
    public func write() throws -> [String] {
        var written = try write(schemaOutputs())
        written += try write(xuiOutputs())
        written += try write([trackingOutput()])
        return written
    }

    private func write(_ outputs: [GeneratedFile]) throws -> [String] {
        var written: [String] = []
        for output in outputs where current(output) != output.contents {
            let url = root.appendingPathComponent(output.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(output.contents.utf8).write(to: url, options: .atomic)
            written.append(output.path)
        }
        return written
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func current(_ output: GeneratedFile) -> String? {
        read(output.path)
    }
}
