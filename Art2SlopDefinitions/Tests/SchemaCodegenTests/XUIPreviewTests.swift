import Foundation
import SchemaCodegen
import Testing
import XUI

@Suite struct XUIPreviewTests {
    let codegen = Codegen(root: GeneratedFilesTests.packageRoot)

    @Test func selectedSeriesShowsItsOwnEpisodes() throws {
        let row = XUIRow(artwork: "artworkUrl", title: XUIText(field: "details/title", fallback: .init(rule: "code")),
                         subtitle: XUIText(rule: "length"))
        var document = XUIModelTests.episodes(row: row, rules: [
            XUIRule(entity: "Episode", name: "code", template: "S{seasonNumber}:E{episodeNumber}"),
            XUIRule(entity: "Episode", name: "length", duration: .init(field: "duration", unit: .seconds, style: .clock)),
        ])
        document.screens.append(XUIScreen(
            id: "library", title: "Library", entity: "Series", presentation: .horizontalPager,
            row: XUIRow(title: XUIText(field: "seriesName")),
            destination: .init(screen: "episodes", items: "episodes", title: "seriesName")
        ))
        let fixture = try String(contentsOf: codegen.root.appendingPathComponent(Codegen.previewPath), encoding: .utf8)
        let preview = try XUIPreview(schema: codegen.schema(), document: document, fixture: fixture) {
            "\($0) \($1.rawValue) \($2.rawValue)"
        }
        let series = try #require(preview.rows["library"])
        let episodes = try #require(preview.destinations["library"])
        #expect(episodes.count == series.count)
        #expect(episodes.first == preview.rows["episodes"])
        #expect(series.first?.destinationTitle == "New Girl")
        #expect(episodes.first?.first?.title == "Pilot")
        #expect(episodes.first?.first?.artwork?.host == "static.tvmaze.com")
        #expect(episodes.first?.first?.subtitle == "1290.0 seconds clock")
        #expect(episodes.first?.first?.rules["code"] == "S1:E1")
        #expect(episodes.dropFirst().first?.last?.title == "S1:E3")
    }

    @Test func editsResolveDefaultsAndMissingFields() throws {
        let row = XUIRow(
            title: XUIText(rule: "length", fallback: XUISource(field: "seriesName")),
            subtitle: XUIText(field: "details/title"),
            caption: XUIText(rule: "status")
        )
        let document = XUIModelTests.episodes(row: row, rules: [
            XUIRule(entity: "Episode", name: "length", duration: .init(field: "duration", unit: .minutes, style: .wide)),
            XUIRule(entity: "Episode", name: "status", template: "{episodeNumber} played {timeWatched}s"),
        ])
        let fixture = """
        {"Episode":[{"identity":"a","seriesName":"A","seasonNumber":1,"episodeNumber":2,"localUrl":"file:///a"}]}
        """
        let preview = try XUIPreview(schema: codegen.schema(), document: document, fixture: fixture) { _, _, _ in
            Issue.record("A missing duration should use the fallback")
            return ""
        }
        let episode = try #require(preview.rows["episodes"]?.first)
        #expect(episode.title == "A")
        #expect(episode.subtitle == nil)
        #expect(episode.caption == "2 played 0.0s")
        #expect(episode.destinationTitle == nil)
        #expect(episode.rules["length"] == nil)
    }

    @Test func invalidDurationDoesNotReachTheFormatter() throws {
        let document = XUIModelTests.episodes(row: XUIRow(title: XUIText(rule: "length")), rules: [
            XUIRule(entity: "Episode", name: "length", duration: .init(field: "duration", unit: .minutes, style: .wide)),
        ])
        let fixture = """
        {"Episode":[{"identity":"a","seriesName":"A","seasonNumber":1,"episodeNumber":2,"localUrl":"file:///a","duration":1e18}]}
        """
        #expect(throws: SchemaError.self) {
            _ = try XUIPreview(schema: codegen.schema(), document: document, fixture: fixture) { _, _, _ in
                Issue.record("Out-of-range seconds reached the formatter")
                return ""
            }
        }
    }
}
