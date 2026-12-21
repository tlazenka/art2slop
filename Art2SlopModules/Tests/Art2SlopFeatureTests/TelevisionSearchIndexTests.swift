import Foundation
import XCTest
@testable import Art2SlopFeature

final class TelevisionSearchIndexTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func doc(_ id: String, _ series: String, _ season: Int = 1, _ episode: Int = 1,
                     title: String = "", summary: String = "", local: Bool = false) -> TelevisionSearchDocument {
        .init(id: id, series: series, season: season, episode: episode, title: title,
              summary: summary, localURL: local ? URL(fileURLWithPath: "/library/\(id).mp4") : nil)
    }

    func testSearchMatchesDiacriticsTitleAndPlainSummaryAcrossFields() throws {
        let index = TelevisionSearchIndex(local: [doc("one", "Café Society", title: "The Pilot",
                                                      summary: "<p>Liz &amp; Jack meet.</p>", local: true)], catalogue: [])
        for term in ["CAFE", "pilot", "jack", "cafe liz", "liz & jack"] {
            let result = try index.search(term)
            XCTAssertEqual(result.local.map(\.id), ["one"], term)
            XCTAssertEqual(result.local.first?.summary, "Liz & Jack meet.")
        }
        XCTAssertEqual(try index.search("pilot missing").localCount, 0)
    }

    func testNumberConstraintsAndSeriesAreCombined() throws {
        let index = TelevisionSearchIndex(local: [doc("two", "The Office", 1, 2, local: true),
                                                 doc("twenty", "The Office", 1, 20, local: true),
                                                 doc("seasonTwo", "The Office", 2, 2, local: true)], catalogue: [])
        for query in ["office s01e02", "OFFICE S1:E2", "office 1x2", "office season 1 episode 2"] {
            XCTAssertEqual(try index.search(query).local.map(\.id), ["two"], query)
        }
        XCTAssertEqual(try index.search("office season 2").local.map(\.id), ["seasonTwo"])
        XCTAssertEqual(try index.search("office S9E9").localCount, 0)
    }

    func testSeedEnrichesMissingFieldsButPreservesLocalMetadataAndIdentity() throws {
        let local = doc("file", "THE OFFICE", title: "", local: true)
        let seed = doc("seed", "The Office", title: "Pilot", summary: "A <b>new</b> arrival")
        let index = TelevisionSearchIndex(local: [local], catalogue: [seed, doc("next", "The Office", 1, 2, title: "Diversity")])
        let result = try index.search("pilot")
        XCTAssertEqual(result.local.first?.id, local.id)
        XCTAssertEqual(result.local.first?.localURL, local.localURL)
        XCTAssertEqual(result.local.first?.title, "Pilot")
        XCTAssertEqual(result.catalogueCount, 0, "An imported catalogue episode is not duplicated")
        let preserved = TelevisionSearchIndex(local: [doc("file", "The Office", title: "My title", local: true)], catalogue: [seed])
        XCTAssertEqual(try preserved.search("my title").local.first?.title, "My title")
    }

    func testCatalogueCannotCreatePlayableFilesAndIncludesSpecials() throws {
        let special = TelevisionSearchDocument(id: "special", series: "The Office", season: 0, episode: nil,
                                              title: "Interview", summary: "Bonus", localURL: nil)
        let index = TelevisionSearchIndex(local: [], catalogue: [special, doc("seed", "The Office", title: "Pilot")])
        let result = try index.search("office")
        XCTAssertEqual(result.localCount, 0)
        XCTAssertEqual(result.catalogueCount, 2)
        XCTAssertTrue(result.catalogue.allSatisfy { $0.localURL == nil })
        XCTAssertFalse(try index.search("Interview").catalogue.isEmpty)
    }

    func testColdStartSuggestionsUseCatalogueAndPreferEqualLocalMatches() throws {
        let index = TelevisionSearchIndex(local: [doc("local", "Zebra", local: true)],
                                          catalogue: [doc("seed", "Alpha"), doc("seed2", "Alpha", 1, 2)])
        let result = try index.search("")
        XCTAssertEqual(result.suggestions.map(\.query), ["Zebra", "Alpha"])
        XCTAssertEqual(result.suggestions.first?.reason, "In your library")
        XCTAssertEqual(result.suggestions.last?.reason, "Bundled TVMaze")
    }

    func testHistoryBoostIsBoundedByRelevanceAndAvailability() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Alpha", title: "Office", local: true),
                                                 doc("b", "Beta", title: "Office Party", local: true)],
                                          catalogue: [doc("remote", "Remote", title: "Office")])
        let signals = TelevisionSearchSignals(series: [
            .init(value: "Beta", count: 100_000, lastUsed: now),
            .init(value: "Remote", count: 100_000, lastUsed: now)
        ])
        let result = try index.search("office", signals: signals, now: now)
        XCTAssertEqual(result.suggestions.first?.query, "Alpha S01E01")
        XCTAssertEqual(result.local.map(\.id), ["a", "b"])
    }

    func testRecentAndFrequentSignalsBreakTiesDeterministically() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Alpha", local: true), doc("z", "Zebra", local: true)], catalogue: [])
        let played = TelevisionSearchSignals(series: [.init(value: "ZEBRA", count: 4, lastUsed: now)])
        let ranked = try index.search("", signals: played, now: now)
        XCTAssertEqual(ranked.suggestions.first?.query, "Zebra")
        XCTAssertEqual(ranked.suggestions.first?.reason, "Played before")
        let stale = TelevisionSearchSignals(series: [.init(value: "Zebra", count: 400, lastUsed: now.addingTimeInterval(-91 * 86400))])
        XCTAssertEqual(try index.search("", signals: stale, now: now).suggestions.first?.query, "Alpha")
    }

    func testHistoryIsDeduplicatedAndStaleTermsDoNotBecomeSuggestions() throws {
        let index = TelevisionSearchIndex(local: [doc("file", "The Office", title: "Pilot", local: true)], catalogue: [])
        let signals = TelevisionSearchSignals(searches: [
            .init(value: "the office", count: 3, lastUsed: now),
            .init(value: "THE OFFICE", count: 1, lastUsed: now),
            .init(value: "deleted show", count: 10, lastUsed: now)
        ])
        let result = try index.search("", signals: signals, now: now)
        XCTAssertEqual(result.suggestions.count, 1)
        XCTAssertEqual(result.suggestions.first?.reason, "Searched before")
    }

    func testQueryMetacharactersAreLiteralAndPunctuationOnlyIsNotMatchAll() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "The Office", local: true)], catalogue: [])
        XCTAssertEqual(try index.search("%_'").localCount, 0)
        XCTAssertEqual(try index.search("' OR 1=1 --").localCount, 0)
        XCTAssertEqual(try index.search("office%_").localCount, 1)
    }

    func testResultsAreStableLimitedAndRebuildReflectsLibraryRemoval() throws {
        let docs = (1...60).map { doc("\($0)", "Series", 1, $0, local: true) }
        let a = try TelevisionSearchIndex(local: docs.reversed(), catalogue: []).search("series")
        let b = try TelevisionSearchIndex(local: docs, catalogue: []).search("series")
        XCTAssertEqual(a.local, b.local)
        XCTAssertEqual(a.localCount, 60)
        XCTAssertEqual(a.local.count, 50)
        XCTAssertEqual(a.local.first?.episode, 1)
        XCTAssertEqual(a.local.last?.episode, 50)
        let rebuilt = TelevisionSearchIndex(local: [], catalogue: [doc("seed", "Series")])
        XCTAssertEqual(try rebuilt.search("series").localCount, 0)
        XCTAssertEqual(try rebuilt.search("series").catalogueCount, 1)
    }

    func testSearchChecksCancellation() async throws {
        let index = TelevisionSearchIndex(local: [doc("file", "Show", local: true)], catalogue: [])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try index.search("Show")
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
    }
}
