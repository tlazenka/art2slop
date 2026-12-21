import Foundation
import Testing
@testable import SchemaCodegen

/// The checked-in generated Swift must be what the generator writes from the
/// checked-in definitions, so a stale or hand-edited file cannot ship.
@Suite struct GeneratedFilesTests {
    /// Art2SlopDefinitions: Tests/SchemaCodegenTests/GeneratedFilesTests.swift is three levels down.
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test func checkedInFilesMatchTheGenerator() throws {
        let codegen = Codegen(root: Self.packageRoot)
        let outputs = try codegen.outputs()
        #expect(outputs.map(\.path) == [
            "Sources/Art2SlopModel/Generated/LibraryValues.generated.swift",
            "Sources/Art2SlopModel/Generated/LibraryModels.generated.swift",
            "Sources/LibraryXUI/Generated/LibraryPaths.generated.swift",
            "Sources/Art2SlopModel/Generated/LibraryRules.generated.swift",
            "Sources/Art2SlopScreens/Generated/LibraryScreens.generated.swift",
            "Sources/Art2SlopScreens/Generated/LibraryPreviewData.generated.swift",
            "Sources/Art2SlopScreens/Generated/LibraryPreviews.generated.swift",
            "Sources/Art2SlopModel/Generated/TrackingEvent.generated.swift",
        ])
        for output in outputs {
            let current = try String(contentsOf: Self.packageRoot.appendingPathComponent(output.path), encoding: .utf8)
            #expect(current == output.contents, "\(output.path) is out of date: run make generate-art2slop")
        }
    }

    @Test func theLibrarySchemaReadsAsWritten() throws {
        let schema = try Codegen(root: Self.packageRoot).schema()
        #expect(schema.id == "urn:tvblaster:library:1")
        #expect(schema.entities.map(\.name) == ["Series", "Episode", "EpisodeDetails", "MediaFile"])
        #expect(schema.entities.map { $0.key?.name } == ["key", "identity", nil, "filename"])
    }
}
