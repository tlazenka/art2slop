import Foundation
import CSQLite
import XCTest
@testable import LocalAnalytics

final class LocalAnalyticsTests: XCTestCase {
    func testWrappedCountsSessionsAndEventOrder() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.logEvent("screen_view", parameters: ["screen_name": .string("Home")],
                                     occurredAt: Date(timeIntervalSince1970: 10))
        try await analytics.logEvent("play_episode", parameters: ["series_name": .string("A")],
                                     occurredAt: Date(timeIntervalSince1970: 20))
        try await analytics.logEvent("play_episode", parameters: ["series_name": .string("B")],
                                     occurredAt: Date(timeIntervalSince1970: 2000))
        let wrapped = try await analytics.wrapped()
        XCTAssertEqual(wrapped.totalEvents, 3)
        XCTAssertEqual(wrapped.sessions, 2)
        XCTAssertEqual(wrapped.favoriteEvent?.event, "play_episode")
        XCTAssertEqual(wrapped.favoriteEvent?.count, 2)
    }

    func testAffinityDoesNotCrossSessionsOrCountSelfTransitions() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        for (at, name) in [(1.0, "A"), (2.0, "B"), (3.0, "A"), (4.0, "B"),
                           (5.0, "B"), (3600.0, "C"), (3601.0, "A")] {
            try await analytics.logEvent("play_episode", parameters: ["series_name": .string(name)],
                                         occurredAt: Date(timeIntervalSince1970: at))
        }
        let affinities = try await analytics.affinities(event: "play_episode", parameter: "series_name")
        XCTAssertEqual(affinities.first?.from, "A")
        XCTAssertEqual(affinities.first?.to, "B")
        XCTAssertEqual(affinities.first?.occurrences, 2)
        XCTAssertFalse(affinities.contains { $0.from == "B" && $0.to == "C" })
        XCTAssertFalse(affinities.contains { $0.from == $0.to })
    }

    func testValidationAndCollectionControl() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        do { try await analytics.logEvent("firebase_hidden") ; XCTFail("reserved name") }
        catch LocalAnalyticsError.invalidName { }
        do { try await analytics.logEvent("valid", parameters: ["bad value": .int(1)]) ; XCTFail("bad key") }
        catch LocalAnalyticsError.invalidName { }
        try await analytics.setUserProperty("test", forName: "cohort")
        await analytics.setAnalyticsCollectionEnabled(false)
        try await analytics.logEvent("screen_view")
        let disabled = try await analytics.wrapped()
        XCTAssertEqual(disabled.totalEvents, 0)
        await analytics.setAnalyticsCollectionEnabled(true)
        try await analytics.logEvent("screen_view")
        let enabled = try await analytics.wrapped()
        XCTAssertEqual(enabled.totalEvents, 1)
    }

    func testDefaultParametersAreOverriddenByEventParameters() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.setDefaultEventParameters(["series_name": .string("Default")])
        try await analytics.logEvent("play_episode")
        try await analytics.logEvent("play_episode", parameters: ["series_name": .string("Override")])
        let pairs = try await analytics.affinities(event: "play_episode", parameter: "series_name")
        XCTAssertEqual(pairs.first?.from, "Default")
        XCTAssertEqual(pairs.first?.to, "Override")
    }

    func testSignOutClearsTheLogAndRetiresOldReferences() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let old = try LocalAnalytics(path: file.path)
        try await old.setUserID("previous_user")
        try await old.setDefaultEventParameters(["series_name": .string("Harbor")])
        try await old.setUserProperty("old", forName: "cohort")
        try await old.logEvent("play_episode")
        try await old.logEvent("sign_out_requested")
        let sessions = try await old.read("SELECT DISTINCT session_id FROM analytics")
        let previous = try XCTUnwrap(sessions.first?["session_id"].string)
        await old.setAnalyticsCollectionEnabled(false)
        try await old.eraseForSignOut()

        let fresh = try LocalAnalytics(path: file.path)
        let profile = try await fresh.read("SELECT * FROM analytics_user_properties")
        XCTAssertTrue(profile.isEmpty)
        try await fresh.logEvent("app_launch")
        await old.setAnalyticsCollectionEnabled(true)
        do {
            try await old.logEvent("playback_time")
            XCTFail("Late writes must not enter the new log")
        } catch LocalAnalyticsError.signedOut {}
        do {
            _ = try await old.read("SELECT * FROM analytics")
            XCTFail("A stale observer must not see the new log")
        } catch LocalAnalyticsError.signedOut {}
        try await old.eraseForSignOut()
        let rows = try await fresh.read("SELECT * FROM analytics")
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row["id"], .integer(1))
        XCTAssertEqual(row["event"], .text("app_launch"))
        XCTAssertEqual(row["user_id"], .text(""))
        XCTAssertEqual(row["properties"], .text("{}"))
        XCTAssertNotEqual(try XCTUnwrap(row["session_id"].string), previous)
    }

    func testFailedSignOutRollsBackAndCanBeRetried() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let log = try LocalAnalytics(path: file.path)
        try await log.logEvent("play_episode")
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let fixture = """
            INSERT INTO analytics_settings VALUES ('setting', 'private');
            CREATE TRIGGER block_erase BEFORE DELETE ON analytics_settings
            BEGIN SELECT RAISE(ABORT, 'cannot erase'); END;
            """
        XCTAssertEqual(sqlite3_exec(database, fixture, nil, nil, nil), SQLITE_OK)
        do {
            try await log.eraseForSignOut()
            XCTFail("A partial erase must fail")
        } catch LocalAnalyticsError.database {}
        let summary = try await log.wrapped()
        XCTAssertEqual(summary.totalEvents, 1)
        XCTAssertEqual(sqlite3_exec(database, "DROP TRIGGER block_erase", nil, nil, nil), SQLITE_OK)
        try await log.eraseForSignOut()
        let fresh = try LocalAnalytics(path: file.path)
        let settings = try await fresh.read("SELECT * FROM analytics_settings")
        XCTAssertTrue(settings.isEmpty)
        let empty = try await fresh.wrapped()
        XCTAssertEqual(empty.totalEvents, 0)
    }

    func testExistingLegacyEventTableIsReadable() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &database), SQLITE_OK)
        let schema = """
            CREATE TABLE analytics (
                id INTEGER PRIMARY KEY,
                occurred_at REAL NOT NULL,
                event TEXT NOT NULL,
                properties TEXT NOT NULL CHECK(json_valid(properties))
            );
            INSERT INTO analytics(occurred_at,event,properties)
                VALUES(100,'filter_finished','{"path":"$.items"}');
            """
        XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)

        // Opening the upgraded collector must retain the original facts.
        let upgraded = try LocalAnalytics(path: file.path)
        let before = try await upgraded.wrapped()
        XCTAssertEqual(before.totalEvents, 1)
        try await upgraded.logEvent("filter_finished", parameters: ["path": .string("$.items")])
        let after = try await upgraded.wrapped()
        XCTAssertEqual(after.totalEvents, 2)
    }
}
