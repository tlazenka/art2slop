import Foundation
import Testing
import XUI
@testable import SchemaCodegen

@Suite struct XUIModelTests {
    static let packageRoot = GeneratedFilesTests.packageRoot

    static func librarySchema() throws -> SchemaDocument {
        try Codegen(root: packageRoot).schema()
    }

    static func episodes(row: XUIRow, rules: [XUIRule] = []) -> XUIDocument {
        XUIDocument(schema: "urn:tvblaster:library:1", rules: rules, screens: [
            XUIScreen(id: "episodes", title: "Episodes", entity: "Episode", presentation: .list, row: row),
        ])
    }

    @Test func theCheckedInDocumentResolvesAgainstTheSchema() throws {
        let codegen = Codegen(root: Self.packageRoot)
        let document = try #require(try codegen.xui())
        let model = try XUIModel(schema: try codegen.schema(), document: document)
        #expect(model.rules.map(\.name) == ["code", "lengthText"])
        #expect(model.screens.map(\.typeName) == ["LibraryScreen", "EpisodesScreen"])
        #expect(model.rootScreens.map(\.screen.id) == ["library"])
        let episodes = try #require(model.screens.last)
        #expect(episodes.title.expression(on: "item") == "item.details?.title ?? item.code")
        #expect(episodes.subtitle?.expression(on: "item") == "item.lengthText")
    }

    @Test func aPathPassesThroughOptionalRelationships() throws {
        let schema = try Self.librarySchema()
        let series = try #require(schema.entity(named: "Series"))
        let path = try XUIModel.path("currentEpisode/details/title", in: series, at: "test", schema: schema)
        #expect(path.expression(on: "item") == "item.currentEpisode?.details?.title")
        #expect(path.isOptional)
        let name = try XUIModel.path("seriesName", in: series, at: "test", schema: schema)
        #expect(name.expression(on: "self") == "self.seriesName")
        #expect(!name.isOptional)
    }

    @Test func aTemplateSplitsIntoTextAndFields() throws {
        let schema = try Self.librarySchema()
        let episode = try #require(schema.entity(named: "Episode"))
        let parts = try XUIModel.templateParts("S{seasonNumber}:E{episodeNumber}", in: episode, at: "test", schema: schema)
        #expect(parts.count == 4)
        #expect(parts.first == .text("S"))
    }

    @Test(arguments: [
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(field: "details/titel"))), "EpisodeDetails has no titel"),
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(field: "seasonNumber"))), "is not a string field"),
        (XUIModelTests.episodes(row: XUIRow(artwork: "localUrl", title: XUIText(field: "seriesName"))), ""),
        (XUIModelTests.episodes(row: XUIRow(artwork: "details/title", title: XUIText(field: "seriesName"))), "is not a uri field"),
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(rule: "missing"))), "has no rule named missing"),
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(field: "seriesName")), rules: [
            XUIRule(entity: "Episode", name: "seriesLength", duration: XUIDuration(field: "seriesName", unit: .minutes, style: .narrow)),
        ]), "needs an integer or number field"),
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(field: "seriesName")), rules: [
            XUIRule(entity: "Episode", name: "seriesName", template: "x"),
        ]), "already has a property named seriesName"),
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(field: "seriesName")), rules: [
            XUIRule(entity: "Episode", name: "label", template: "{details/title}"),
        ]), "must be a non-optional"),
        (XUIModelTests.episodes(row: XUIRow(title: XUIText(field: "seriesName")), rules: [
            XUIRule(entity: "Episode", name: "label", template: "S{seasonNumber"),
        ]), "not closed"),
    ])
    func reportsWhatTheSchemaDoesNotHave(_ document: XUIDocument, _ message: String) throws {
        let schema = try Self.librarySchema()
        if message.isEmpty {
            #expect(throws: Never.self) { _ = try XUIModel(schema: schema, document: document) }
            return
        }
        do {
            _ = try XUIModel(schema: schema, document: document)
            Issue.record("Expected an error containing \"\(message)\"")
        } catch let error as SchemaError {
            #expect(error.message.contains(message), "\(error.message)")
        }
    }

    @Test func aDestinationMustListItsScreensEntity() throws {
        let schema = try Self.librarySchema()
        let document = XUIDocument(schema: "urn:tvblaster:library:1", rules: [], screens: [
            XUIScreen(id: "library", title: "Library", entity: "Series", presentation: .list,
                      row: XUIRow(title: XUIText(field: "seriesName")),
                      destination: XUIDestination(screen: "other", items: "episodes")),
            XUIScreen(id: "other", title: "Other", entity: "MediaFile", presentation: .list,
                      row: XUIRow(title: XUIText(field: "filename"))),
        ])
        #expect(throws: SchemaError.self) { _ = try XUIModel(schema: schema, document: document) }
    }

    @Test func canonicalJSONSortsMembersAndEscapesOnlyWhatJSONNeeds() throws {
        let value = try JSONValue.parse(#"{"b": [1, {}], "a": "x\u0001\"\\\/", "c": []}"#)
        #expect(value.canonicalText() == """
        {
          "a": "x\\u0001\\"\\\\/",
          "b": [
            1,
            {}
          ],
          "c": []
        }

        """)
    }
}
