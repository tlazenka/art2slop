import Foundation
import XCTest
@testable import LocalAnalytics

final class AnalyticsReadTests: XCTestCase {
    func testNamedParametersJSONQueriesAndTypedColumns() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        try await db.logEvent("play_episode", parameters: ["series_name": .string("The Office"), "season": .int(1)],
                              occurredAt: Date(timeIntervalSince1970: 100))
        try await db.logEvent("play_episode", parameters: ["series_name": .string("The Office"), "season": .int(2)],
                              occurredAt: Date(timeIntervalSince1970: 200))
        try await db.logEvent("search", parameters: ["search_term": .string("office")],
                              occurredAt: Date(timeIntervalSince1970: 300))

        let rows = try await db.read("""
            SELECT json_extract(properties, '$.series_name') AS series_name,
                   COUNT(*) AS plays, AVG(json_extract(properties, '$.season')) AS season, NULL AS "nothing"
            FROM analytics
            WHERE event = :event AND occurred_at >= :start
            GROUP BY series_name
            """, parameters: ["event": .text("play_episode"), "start": .real(0)])

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].columns, ["series_name", "plays", "season", "nothing"])
        XCTAssertEqual(rows[0]["series_name"], .text("The Office"))
        XCTAssertEqual(rows[0]["plays"], .integer(2))
        XCTAssertEqual(rows[0]["season"].double, 1.5)
        XCTAssertEqual(rows[0]["nothing"], .null)
        XCTAssertEqual(rows[0]["missing"], .null)
        XCTAssertEqual(rows[0]["plays"].int, 2)
        XCTAssertNil(rows[0]["series_name"].int)
    }

    func testAParameterUsedTwiceIsBoundOnceAndExtraParametersAreIgnored() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        let rows = try await db.read("SELECT :value + :value AS doubled",
                                     parameters: ["value": .integer(21), "unused": .text("x")])
        XCTAssertEqual(rows.first?["doubled"], .integer(42))
    }

    func testWritesSecondStatementsAndMissingOrPositionalParametersAreRefused() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        try await db.logEvent("search", parameters: ["search_term": .string("kept")])
        for sql in [
            "DELETE FROM analytics",
            "SELECT 1; DELETE FROM analytics",
            "SELECT 1; SELECT 2",
            "   ",
        ] {
            do {
                _ = try await db.read(sql)
                XCTFail("Accepted: \(sql)")
            } catch let error as LocalAnalyticsError {
                XCTAssertEqual(error, .invalidValue("sql"), sql)
            }
        }
        do {
            _ = try await db.read("SELECT :start AS start")
            XCTFail("Accepted a missing parameter")
        } catch let error as LocalAnalyticsError {
            XCTAssertEqual(error, .invalidValue("start"))
        }
        do {
            _ = try await db.read("SELECT ? AS anything")
            XCTFail("Accepted a positional parameter")
        } catch let error as LocalAnalyticsError {
            XCTAssertEqual(error, .invalidValue("?"))
        }
        let remaining = try await db.read("SELECT COUNT(*) AS events FROM analytics;\n")
        XCTAssertEqual(remaining.first?["events"], .integer(1), "Nothing was deleted")
    }

    func testInvalidSQLReportsTheDatabaseError() async throws {
        let db = try LocalAnalytics(path: ":memory:")
        do {
            _ = try await db.read("SELECT missing_column FROM analytics")
            XCTFail("Accepted invalid SQL")
        } catch let error as LocalAnalyticsError {
            guard case let .database(reason) = error else { return XCTFail("Unexpected \(error)") }
            XCTAssertTrue(reason.contains("missing_column"), reason)
        }
    }
}
