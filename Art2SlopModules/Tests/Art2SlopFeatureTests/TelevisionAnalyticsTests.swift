import Foundation
import LocalAnalytics
import Art2SlopWrapped
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

final class TelevisionAnalyticsTests: XCTestCase {
    func testGeneratedFollowsTriggerAccountPromptAndExclusionLeavesBluetoothEligible() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        let queries = try TelevisionWrappedQueries()
        for event in [TrackingEvent.appLaunch, .appLaunch, .followShow(seriesName: "Harbor"), .unfollowShow(seriesName: "Harbor")] {
            try await log.logTelevisionEvent(event)
        }
        let before = try await queries.featurePrompt(from: log)
        XCTAssertNil(before)
        // The former profile tip must not suppress username setup after an upgrade.
        try await log.logTelevisionEvent(.featurePromptShown(promptID: "account_email"))
        try await log.logTelevisionEvent(.followShow(seriesName: "Orchard"))
        let eligible = try await queries.featurePrompt(from: log)
        XCTAssertEqual(eligible?.id, "account_username")
        for _ in 0..<3 { try await log.logTelevisionEvent(.playPause) }
        let other = try await queries.featurePrompt(from: log, excluding: ["account_username"])
        XCTAssertEqual(other?.id, "bluetooth_button")
    }

    func testGeneratedEventsDriveTheBluetoothRule() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        let queries = try TelevisionWrappedQueries()
        for event in [TrackingEvent.appLaunch, .playPause, .playPause, .appLaunch] {
            try await log.logTelevisionEvent(event)
        }
        let before = try await queries.featurePrompt(from: log)
        XCTAssertNil(before)

        try await log.logTelevisionEvent(.playPause)
        let eligible = try await queries.featurePrompt(from: log)
        let prompt = try XCTUnwrap(eligible)
        XCTAssertEqual(prompt.id, "bluetooth_button")
        try await log.logTelevisionEvent(.featurePromptShown(promptID: prompt.id))
        let after = try await queries.featurePrompt(from: log)
        XCTAssertNil(after)
    }

    func testWrappedCountsGeneratedPlaybackEvents() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        let events: [TrackingEvent] = [
            .playEpisode(seriesName: "Harbor", season: 1, episode: 2, origin: .autoplay),
            .playbackTime(seconds: 60, mediaKind: .video, seriesName: "Harbor", season: 1, episode: 2),
            .episodeFinished(seriesName: "Harbor", season: 1, episode: 2),
            .playMedia(mediaKind: .audio, mediaTitle: "Rain", origin: .manual),
            .playbackTime(seconds: 30, mediaKind: .audio, mediaTitle: "Rain"),
            .mediaFinished(mediaKind: .audio, mediaTitle: "Rain"),
        ]
        for event in events { try await log.logTelevisionEvent(event) }
        let summary = try await TelevisionWrappedQueries().rows(
            "wrapped_summary", from: log, start: nil, end: nil, fallbackOffset: 0, today: "", limit: 1
        )
        let row = try XCTUnwrap(summary.first)
        XCTAssertEqual(row["episode_plays"], .integer(1))
        XCTAssertEqual(row["file_plays"], .integer(1))
        XCTAssertEqual(row["finishes"], .integer(2))
        XCTAssertEqual(row["series"], .integer(1))
        XCTAssertEqual(row["watched_seconds"], .integer(60))
        XCTAssertEqual(row["listened_seconds"], .integer(30))
    }

    func testGeneratedSearchWritesTheFieldsReadBySQLite() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: -18_000))
        try await log.logTelevisionEvent(
            .search(searchTerm: "rain sounds", tokenCount: 1, resultCount: 0, transcriptResultCount: 2),
            at: time, timeZone: zone
        )

        // Pin the names and types independently of the generated Swift.
        let rows = try await log.read("""
            SELECT event, occurred_at, json_extract(properties, '$.utc_offset') AS offset_seconds,
                   json_extract(properties, '$.search_term') AS term, json_extract(properties, '$.source') AS source,
                   json_extract(properties, '$.token_count') AS tokens,
                   json_extract(properties, '$.result_count') AS results,
                   json_extract(properties, '$.transcript_result_count') AS said,
                   json_type(properties, '$.query_truncated') AS truncated
            FROM analytics
            """)
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row["event"], .text("search"))
        XCTAssertEqual(row["occurred_at"], .real(time.timeIntervalSince1970))
        XCTAssertEqual(row["offset_seconds"], .integer(-18_000))
        XCTAssertEqual(row["term"], .text("rain sounds"))
        XCTAssertEqual(row["source"], .text("search_field"))
        XCTAssertEqual(row["tokens"], .integer(1))
        XCTAssertEqual(row["results"], .integer(0))
        XCTAssertEqual(row["said"], .integer(2))
        XCTAssertEqual(row["truncated"], .null)
    }
}
