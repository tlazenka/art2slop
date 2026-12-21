import Foundation
import XCTest
@testable import LocalAnalytics

final class AnalyticsParameterUsageTests: XCTestCase {
    func testFrequencyThenRecencyThenValueOrderAndInclusiveWindow() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        for (term, time) in [("old", 9.0), ("b", 10), ("a", 10), ("c", 11), ("d", 12), ("d", 13)] {
            try await db.logEvent("search", parameters: ["search_term": .string(term)], occurredAt: Date(timeIntervalSince1970: time))
        }
        let values = try await db.parameterUsage(event: "search", parameter: "search_term", since: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(values.map(\.value), ["d", "c", "a", "b"])
        XCTAssertEqual(values.map(\.count), [2, 1, 1, 1])
        XCTAssertEqual(values.first?.lastOccurredAt, Date(timeIntervalSince1970: 13))
    }

    func testParameterTypesEventIsolationLimitsAndNoMutation() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        try await db.logEvent("search", parameters: ["search_term": .int(42)])
        try await db.logEvent("search", parameters: ["search_term": .string("   ")])
        try await db.logEvent("search")
        try await db.logEvent("play_episode", parameters: ["search_term": .string("wrong event")])
        for value in ["a", "b", "c"] { try await db.logEvent("search", parameters: ["search_term": .string(value)]) }
        let cutoff = Date(timeIntervalSince1970: 0)
        let limited = try await db.parameterUsage(event: "search", parameter: "search_term", since: cutoff, limit: 2)
        XCTAssertEqual(limited.count, 2)
        XCTAssertTrue(limited.allSatisfy { ["a", "b", "c"].contains($0.value) })
        let empty = try await db.parameterUsage(event: "search", parameter: "search_term", since: cutoff, limit: -1)
        XCTAssertTrue(empty.isEmpty)
        let summary = try await db.wrapped()
        XCTAssertEqual(summary.totalEvents, 7)
    }

    func testTextIsBoundAndValidationRejectsInvalidPaths() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        let term = "' OR 1=1; DROP TABLE analytics;--"
        try await db.logEvent("search", parameters: ["search_term": .string(term)])
        let values = try await db.parameterUsage(event: "search", parameter: "search_term", since: .distantPast)
        XCTAssertEqual(values.first?.value, term)
        do {
            _ = try await db.parameterUsage(event: "search", parameter: "search_term') OR 1=1", since: .distantPast)
            XCTFail("Expected invalid parameter name")
        } catch LocalAnalyticsError.invalidName {}
        let summary = try await db.wrapped()
        XCTAssertEqual(summary.totalEvents, 1)
    }

    func testReopenPreservesCountsAndHonorsCollectionDisablement() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let db = try LocalAnalytics(path: file.path)
        try await db.logEvent("search", parameters: ["search_term": .string("pilot")])
        await db.setAnalyticsCollectionEnabled(false)
        try await db.logEvent("search", parameters: ["search_term": .string("not stored")])
        let reopened = try LocalAnalytics(path: file.path)
        let values = try await reopened.parameterUsage(event: "search", parameter: "search_term", since: .distantPast)
        XCTAssertEqual(values.map(\.value), ["pilot"])
    }
}
