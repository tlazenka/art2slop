import Foundation
import LibraryXUI
import SchemaCodegen
import Testing
import Art2SlopModel
import XUI

/// The DSL in LibraryXUI and the checked-in x-ui file must agree, so the
/// generated rules and screens are what the DSL says.
@Suite struct LibraryXUITests {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test func theDSLExportsTheCheckedInXUIFile() throws {
        let document = try LibraryXUI.definition.document(paths: LibraryPaths.name(of:))
        let url = Self.packageRoot.appendingPathComponent(Codegen.xuiPath)
        let checkedIn = try String(contentsOf: url, encoding: .utf8)
        #expect(try JSONDecoder().decode(XUIDocument.self, from: Data(checkedIn.utf8)) == document)
        #expect(try XUIExport.canonicalJSON(document) == checkedIn,
                "\(Codegen.xuiPath) is out of date: run make export-art2slop-xui")
        try Codegen(root: Self.packageRoot).validate(document)
    }

    @Test func keyPathsResolveToSchemaFields() {
        #expect(LibraryPaths.name(of: \Episode.details?.summary) == "details/summary")
        #expect(LibraryPaths.name(of: \Series.currentEpisode?.details?.title) == "currentEpisode/details/title")
        #expect(LibraryPaths.name(of: \Series.episodes) == "episodes")
        #expect(LibraryPaths.name(of: \Episode.lengthText) == nil, "Rules are not schema fields")
    }

    @Test func aKeyPathOutsideTheSchemaIsAnError() {
        let definition = XUIDefinition(schema: "urn:test:1") {
            Screen("library", title: "Library", of: Series.self, presentation: .list) {
                Title(\.seriesName)
            }
        }
        #expect(throws: XUIError.self) {
            try definition.document(paths: { _ in nil })
        }
    }

    @Test func aRuleIsListedOnceAndTwoDifferentRulesCannotShareAName() throws {
        let first = Rule<Episode>.duration("length", of: \.duration, unit: .seconds, style: .narrow)
        let other = Rule<Episode>.duration("length", of: \.timeWatched, unit: .seconds, style: .clock)
        let reused = XUIDefinition(schema: "urn:tvblaster:library:1", rules: [first]) {
            Screen("episodes", title: "Episodes", of: Episode.self, presentation: .list) {
                Title(first)
                Subtitle(first)
            }
        }
        #expect(try reused.document(paths: LibraryPaths.name(of:)).rules.count == 1)

        let clashing = XUIDefinition(schema: "urn:tvblaster:library:1", rules: [first, other]) {
            Screen("episodes", title: "Episodes", of: Episode.self, presentation: .list) {
                Title(\.seriesName)
            }
        }
        #expect(throws: XUIError.self) {
            try clashing.document(paths: LibraryPaths.name(of:))
        }
    }

    @Test func aScreenNeedsOneTitle() {
        let untitled = XUIDefinition(schema: "urn:tvblaster:library:1") {
            Screen("episodes", title: "Episodes", of: Episode.self, presentation: .list) {
                Artwork(\.artworkUrl)
            }
        }
        #expect(throws: XUIError.self) {
            try untitled.document(paths: LibraryPaths.name(of:))
        }
    }
}
