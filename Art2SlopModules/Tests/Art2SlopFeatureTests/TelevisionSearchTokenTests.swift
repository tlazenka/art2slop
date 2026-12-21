import Foundation
import XCTest
@testable import Art2SlopFeature

final class TelevisionSearchTokenTests: XCTestCase {
    private func doc(_ id: String, _ series: String, _ season: Int? = 1, _ episode: Int? = 1,
                     title: String = "Pilot", summary: String = "", local: Bool = true) -> TelevisionSearchDocument {
        .init(id: id, series: series, season: season, episode: episode, title: title,
              summary: summary, localURL: local ? URL(fileURLWithPath: "/\(id).mp4") : nil)
    }

    func testSeriesTokenMatchesTheFieldNotItsTitleOrSummary() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "The Office"),
                                                  doc("b", "The Office Reunion"),
                                                  doc("c", "Other", title: "The Office", summary: "The Office")], catalogue: [])
        XCTAssertEqual(try index.search("", tokens: [.series("THE OFFICE")]).local.map(\.id), ["a"])
        XCTAssertEqual(try index.search("office").localCount, 3)
    }

    func testTokensAndFreeTextIntersect() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Office", 2, 1, title: "Arrival"),
                                                  doc("b", "Office", 1, 1, title: "Arrival"),
                                                  doc("c", "Office", 2, 2, title: "Departure"),
                                                  doc("d", "Other", 2, 1, title: "Arrival")], catalogue: [])
        let result = try index.search("arrival", tokens: [.series("office"), .season(2)])
        XCTAssertEqual(result.local.map(\.id), ["a"])
        XCTAssertEqual(try index.search("S01E01", tokens: [.season(2)]).localCount, 0)
    }

    func testEpisodeTokenIncludesSeriesAndExactNumbers() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Office", 1, 2), doc("b", "Office", 1, 20),
                                                  doc("c", "Other", 1, 2)], catalogue: [])
        let result = try index.search("", tokens: [.episode(series: "office", season: 1, episode: 2)])
        XCTAssertEqual(result.local.map(\.id), ["a"])
    }

    func testRemovingTokensWidensResultsAndTokenOnlyRequestIsActive() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Office", 1), doc("b", "Office", 2),
                                                  doc("c", "Other", 2)], catalogue: [])
        let request = TelevisionSearchRequest(query: "", local: [], tokens: [.series("Office"), .season(2)])
        XCTAssertTrue(request.isSearching)
        XCTAssertEqual(try index.search("", tokens: request.tokens).localCount, 1)
        XCTAssertEqual(try index.search("", tokens: [.series("Office")]).localCount, 2)
        XCTAssertEqual(try index.search("").localCount, 3)
        XCTAssertFalse(TelevisionSearchRequest(query: "  ", local: []).isSearching)
    }

    func testConflictingTokensAreNotSilentlyDropped() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Office"), doc("b", "Other")], catalogue: [])
        let result = try index.search("", tokens: [.series("Office"), .series("Other")])
        XCTAssertEqual(result.localCount, 0)
        XCTAssertTrue(result.suggestions.isEmpty)
    }

    func testTokenIdentityIsStableAcrossCaseDiacriticsAndDuplicateValues() throws {
        let a = TelevisionSearchToken.series("CAFÉ")
        let b = TelevisionSearchToken.series("cafe")
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.id, b.id)
        XCTAssertEqual(Set([a, b]).count, 1)
        let index = TelevisionSearchIndex(local: [doc("a", "Café")], catalogue: [])
        XCTAssertEqual(try index.search("", tokens: [a, b]).localCount, 1)
    }

    func testMetadataOffersTypedSeriesThenSeasonsThenEpisodes() throws {
        let index = TelevisionSearchIndex(local: [doc("a", "Office", 1, 1), doc("b", "Office", 2, 1)], catalogue: [])
        XCTAssertEqual(try index.search("").suggestions.first?.token, .series("Office"))
        let seasons = try index.search("", tokens: [.series("Office")]).suggestions
        XCTAssertEqual(Set(seasons.compactMap(\.token)), [.season(1), .season(2)])
        let episodes = try index.search("", tokens: [.series("Office"), .season(2)]).suggestions
        XCTAssertEqual(episodes.first?.token, .episode(series: "Office", season: 2, episode: 1))
    }

    func testSelectedTokensAreNotSuggestedAgain() throws {
        let token = TelevisionSearchToken.episode(series: "Office", season: 1, episode: 1)
        let index = TelevisionSearchIndex(local: [doc("a", "Office")], catalogue: [])
        let result = try index.search("", tokens: [.series("Office"), .season(1), token])
        XCTAssertFalse(result.suggestions.contains { $0.token == token || $0.token == .series("Office") || $0.token == .season(1) })
        XCTAssertEqual(result.localCount, 1)
    }

    func testHistoryTextCompletionRetainsCurrentFilters() throws {
        let now = Date()
        let index = TelevisionSearchIndex(local: [doc("a", "Office", title: "Pilot"),
                                                  doc("b", "Other", title: "Elsewhere")], catalogue: [])
        let signals = TelevisionSearchSignals(searches: [
            .init(value: "pilot", count: 2, lastUsed: now),
            .init(value: "elsewhere", count: 20, lastUsed: now)
        ])
        let result = try index.search("", tokens: [.series("Office")], signals: signals, now: now)
        let history = try XCTUnwrap(result.suggestions.first { $0.query == "pilot" })
        XCTAssertNil(history.token, "Historical text stays a native string completion")
        XCTAssertFalse(result.suggestions.contains { $0.query == "elsewhere" })
        XCTAssertEqual(try index.search(history.query, tokens: [.series("Office")]).local.map(\.id), ["a"])
    }

    func testNumberlessSpecialsStayTextAndCatalogueOnly() throws {
        let index = TelevisionSearchIndex(local: [], catalogue: [doc("special", "Office", 0, nil, title: "Interview", local: false)])
        let result = try index.search("interview", tokens: [.series("Office")])
        XCTAssertEqual(result.localCount, 0)
        XCTAssertEqual(result.catalogueCount, 1)
        XCTAssertNil(try XCTUnwrap(result.suggestions.first).token)
    }

    func testRequestIdentityIncludesTokensAndHistoryIncludesTokenOnlySubmissions() {
        let plain = TelevisionSearchRequest(query: "", local: [])
        let tokenized = TelevisionSearchRequest(query: "", local: [], tokens: [.series("Office")])
        XCTAssertNotEqual(plain, tokenized)
        XCTAssertEqual(tokenized.historyText, "Office")
        let episode = TelevisionSearchToken.episode(series: "Office", season: 2, episode: 3)
        let compound = TelevisionSearchRequest(query: "arrival", local: [], tokens: [.series("Office"), .season(2), episode])
        XCTAssertEqual(compound.historyText, "Office S02E03 arrival")
    }

    func testAnalyticsNeverOverridesTokenEligibility() throws {
        let now = Date()
        let index = TelevisionSearchIndex(local: [doc("a", "Office"), doc("b", "Other")], catalogue: [])
        let signals = TelevisionSearchSignals(series: [.init(value: "Other", count: 99_999, lastUsed: now)])
        let result = try index.search("pilot", tokens: [.series("Office")], signals: signals, now: now)
        XCTAssertEqual(result.local.map(\.id), ["a"])
        XCTAssertTrue(result.suggestions.allSatisfy { $0.query.hasPrefix("Office") })
    }
}
