import Foundation
import LocalAnalytics
import XCTest
@testable import Art2SlopFeature

@MainActor
final class TelevisionSearchModelTests: XCTestCase {
    func testOlderRequestCannotPublishAfterNewerCompletion() async throws {
        let service = ControlledSearchService()
        let model = TelevisionSearchModel(service: service, debounceNanoseconds: 0)
        let old = TelevisionSearchRequest(query: "old", local: [])
        let new = TelevisionSearchRequest(query: "new", local: [])
        let a = Task { await model.refresh(old, analytics: nil) }
        await service.waitForRequest(old)
        let b = Task { await model.refresh(new, analytics: nil) }
        await service.waitForRequest(new)
        await service.complete(new, count: 2)
        await b.value
        await service.complete(old, count: 9)
        await a.value
        XCTAssertEqual(model.resolvedRequest, new)
        XCTAssertEqual(model.output.localCount, 2)
    }

    func testCancelledRequestCannotPublishEvenWhenProviderIgnoresCancellation() async throws {
        let service = ControlledSearchService()
        let model = TelevisionSearchModel(service: service, debounceNanoseconds: 0)
        let request = TelevisionSearchRequest(query: "cancelled", local: [])
        let task = Task { await model.refresh(request, analytics: nil) }
        await service.waitForRequest(request)
        task.cancel()
        await service.complete(request, count: 1)
        await task.value
        XCTAssertNil(model.resolvedRequest)
    }

    func testTextAndTokenEditsDoNotLogOrInventSuggestionSelection() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        let service = TelevisionSearchService(loadCatalogue: { [] })
        let model = TelevisionSearchModel(service: service, debounceNanoseconds: 0)
        for text in ["p", "pi", "pilot"] {
            model.query = text
            await model.refresh(.init(query: text, local: []), analytics: analytics)
        }
        model.tokens = [.series("Office")]
        await model.refresh(.init(query: "pilot", local: [], tokens: model.tokens), analytics: analytics)
        model.tokens = []
        let request = TelevisionSearchRequest(query: "pilot", local: [])
        await model.refresh(request, analytics: analytics)
        let before = try await analytics.wrapped()
        XCTAssertEqual(before.totalEvents, 0)
        model.submit(request, analytics: analytics)
        await model.flushEvents()
        let after = try await analytics.wrapped()
        XCTAssertEqual(after.eventCounts.first { $0.event == "search" }?.count, 1)
        XCTAssertNil(after.eventCounts.first { $0.event == "select_content" })
        XCTAssertEqual(model.historyRevision, 1)
    }

    func testOnlyPlayableResultsLogSelectionsAndNeverLogFilePaths() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        let model = TelevisionSearchModel(debounceNanoseconds: 0)
        let remote = TelevisionSearchDocument(id: "tvmaze:1", series: "Show", season: 1, episode: 2,
                                             title: "Title", summary: "", localURL: nil)
        let local = TelevisionSearchDocument(id: "file:/private/episode", series: "Show", season: 1, episode: 2,
                                            title: "Title", summary: "", localURL: URL(fileURLWithPath: "/private/episode.mp4"))
        model.select(remote, analytics: analytics)
        model.select(local, analytics: analytics)
        await model.flushEvents()
        let values = try await analytics.parameterUsage(event: "select_content", parameter: "item_id", since: .distantPast)
        XCTAssertEqual(values.map(\.value), ["Show S01E02"])
        XCTAssertFalse(values.contains { $0.value.contains("private") })
    }

    func testNoCatalogueShipsWithTheApp() async throws {
        let service = TelevisionSearchService()
        let result = try await service.search(.init(query: "office pilot", local: []), analytics: nil)
        XCTAssertEqual(result.localCount, 0)
        XCTAssertTrue(result.catalogue.isEmpty, "Search covers only the user's own library")
    }

    func testServiceInvalidatesLibraryIndexOnRemoval() async throws {
        let service = TelevisionSearchService(loadCatalogue: {
            [.init(id: "seed", series: "Show", season: 1, episode: 1, title: "Pilot", summary: "Arrival", localURL: nil)]
        })
        let local = TelevisionSearchDocument(id: "local", series: "Show", season: 1, episode: 1,
                                            title: "", summary: "", localURL: URL(fileURLWithPath: "/Show.mp4"))
        let first = try await service.search(.init(query: "pilot", local: [local]), analytics: nil)
        XCTAssertEqual(first.localCount, 1)
        XCTAssertEqual(first.catalogueCount, 0)
        let second = try await service.search(.init(query: "pilot", local: []), analytics: nil)
        XCTAssertEqual(second.localCount, 0)
        XCTAssertEqual(second.catalogueCount, 1)
    }

    func testTokenRemovalSupersedesPendingTokenOnlyResults() async throws {
        let service = ControlledSearchService()
        let model = TelevisionSearchModel(service: service, debounceNanoseconds: 0)
        let old = TelevisionSearchRequest(query: "", local: [], tokens: [.series("Office")])
        let new = TelevisionSearchRequest(query: "", local: [])
        let a = Task { await model.refresh(old, analytics: nil) }
        await service.waitForRequest(old)
        let b = Task { await model.refresh(new, analytics: nil) }
        await service.waitForRequest(new)
        await service.complete(new, count: 10)
        await b.value
        await service.complete(old, count: 1)
        await a.value
        XCTAssertEqual(model.resolvedRequest, new)
        XCTAssertEqual(model.output.localCount, 10)
    }

    func testServiceForwardsTokensWithoutRequiringFreeText() async throws {
        let service = TelevisionSearchService(loadCatalogue: {
            [.init(id: "a", series: "Office", season: 2, episode: 1, title: "Pilot", summary: "", localURL: nil),
             .init(id: "b", series: "Other", season: 2, episode: 1, title: "Office", summary: "", localURL: nil)]
        })
        let result = try await service.search(.init(query: "", local: [], tokens: [.series("Office"), .season(2)]), analytics: nil)
        XCTAssertEqual(result.catalogue.map(\.id), ["a"])
    }

    func testTokenOnlySubmissionIncludesContextAndHonorsCollectionSetting() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        let model = TelevisionSearchModel(service: TelevisionSearchService(loadCatalogue: { [] }), debounceNanoseconds: 0)
        model.tokens = [.series("Office"), .season(2), .episode(series: "Office", season: 2, episode: 3)]
        let request = TelevisionSearchRequest(query: "", local: [], tokens: model.tokens)
        model.submit(request, analytics: analytics)
        await model.flushEvents()
        let history = try await analytics.parameterUsage(event: "search", parameter: "search_term", since: .distantPast)
        XCTAssertEqual(history.map(\.value), ["Office S02E03"])
        let sources = try await analytics.parameterUsage(event: "search", parameter: "source", since: .distantPast)
        XCTAssertEqual(sources.map(\.value), ["search_field"])
        await analytics.setAnalyticsCollectionEnabled(false)
        model.submit(request, analytics: analytics)
        await model.flushEvents()
        let summary = try await analytics.wrapped()
        XCTAssertEqual(summary.totalEvents, 1)
    }
}

/// Tests control completion order; no sleeps or assertions racing task startup.
private actor ControlledSearchService: TelevisionSearchProviding {
    private var requests: [TelevisionSearchRequest: CheckedContinuation<TelevisionSearchOutput, Error>] = [:]
    private var arrivals: [TelevisionSearchRequest: CheckedContinuation<Void, Never>] = [:]

    func search(_ request: TelevisionSearchRequest, analytics: LocalAnalytics?) async throws -> TelevisionSearchOutput {
        try await withCheckedThrowingContinuation { continuation in
            requests[request] = continuation
            arrivals.removeValue(forKey: request)?.resume()
        }
    }

    func waitForRequest(_ request: TelevisionSearchRequest) async {
        if requests[request] != nil { return }
        await withCheckedContinuation { arrivals[request] = $0 }
    }

    func complete(_ request: TelevisionSearchRequest, count: Int) {
        var result = TelevisionSearchOutput()
        result.localCount = count
        requests.removeValue(forKey: request)?.resume(returning: result)
    }
}
