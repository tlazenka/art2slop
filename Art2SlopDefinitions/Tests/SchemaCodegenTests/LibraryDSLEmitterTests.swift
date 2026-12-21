import Foundation
import Testing
import XUI
@testable import SchemaCodegen

@Suite struct LibraryDSLEmitterTests {
    let codegen = Codegen(root: GeneratedFilesTests.packageRoot)

    @Test func savingTheCurrentDesignLeavesItsSourceAndCommentsIntact() throws {
        let document = try #require(try codegen.xui())
        let source = try String(contentsOf: codegen.root.appendingPathComponent(Codegen.libraryDSLPath), encoding: .utf8)
        #expect(try codegen.libraryDSL(for: document) == source)
    }

    @Test func emitsTypedPathsDistinctRuleNamesAndLiteralText() throws {
        let document = XUIDocument(schema: "urn:tvblaster:library:1", rules: [
            XUIRule(entity: "Episode", name: "code", template: "Part \"{episodeNumber}\"\n\\(literal)"),
            XUIRule(entity: "Series", name: "code", template: "{seriesName}"),
            XUIRule(entity: "Series", name: "definition", duration: .init(
                field: "currentEpisode/duration", unit: .minutes, style: .wide
            )),
        ], screens: [
            XUIScreen(id: "library", title: #"My "shows""#, entity: "Series", presentation: .list, row: .init(
                title: .init(field: "currentEpisode/details/title", fallback: .init(rule: "code")),
                subtitle: .init(rule: "definition", fallback: .init(field: "seriesName")),
                caption: .init(field: "currentEpisode/details/summary")
            )),
        ])
        let source = try codegen.libraryDSL(for: document)
        #expect(source.contains(#"rules: [code, series_code, series_definition]"#))
        #expect(source.contains(#"template("code", "Part \"{episodeNumber}\"\n\\(literal)")"#))
        #expect(source.contains(#""definition", of: \.currentEpisode?.duration, unit: .minutes, style: .wide"#))
        #expect(source.contains(#"title: "My \"shows\"""#))
        #expect(source.contains(#"Title(\.currentEpisode?.details?.title, fallback: .rule(series_code))"#))
        #expect(source.contains(#"Subtitle(series_definition, fallback: .field(\.seriesName))"#))
        #expect(source.contains(#"Caption(\.currentEpisode?.details?.summary)"#))
    }

    @Test func rejectsBindingsThatCannotCompileInTheDSL() throws {
        var document = XUIDocument(schema: "urn:tvblaster:library:1", rules: [], screens: [
            XUIScreen(id: "library", title: "Library", entity: "Series", presentation: .list,
                      row: .init(title: .init(field: "seriesName")),
                      destination: .init(screen: "episodes", items: "episodes", title: "currentEpisode/details/title")),
            XUIScreen(id: "episodes", title: "Episodes", entity: "Episode", presentation: .list,
                      row: .init(title: .init(field: "seriesName"))),
        ])
        #expect(throws: SchemaError.self) { try codegen.libraryDSL(for: document) }
        document.screens[0].destination = nil
        document.screens[0].row.title = .init(field: "seriesName", fallback: .init(field: "key"))
        #expect(throws: SchemaError.self) { try codegen.libraryDSL(for: document) }
        document.screens[0].row.title.fallback = nil
        document.screens[0].title = "Library\n#warning()"
        #expect(throws: SchemaError.self) { try codegen.libraryDSL(for: document) }
    }
}
