import Foundation
import LocalAnalytics
import XCTest
@testable import Art2SlopWrapped

/// Runs the same fixtures as scripts/television_wrapped.py through
/// LocalAnalytics and the bundled queries.
final class TelevisionWrappedQueryTests: XCTestCase {
    func testEveryFixtureCaseReturnsItsExpectedRows() async throws {
        let checked = try await runCases(of: "wrapped")
        XCTAssertEqual(checked, 32, "Every fixture expectation ran")
    }

    func testEverySuggestionCaseReturnsItsExpectedRows() async throws {
        let checked = try await runCases(of: "suggestions")
        XCTAssertEqual(checked, 9, "Every fixture expectation ran")
    }

    func testEveryAffinityCaseReturnsItsExpectedRows() async throws {
        let checked = try await runCases(of: "affinities")
        XCTAssertEqual(checked, 6, "Every fixture expectation ran")
    }

    func testEveryFeaturePromptCaseReturnsItsExpectedRows() async throws {
        let checked = try await runCases(of: "feature_prompt")
        XCTAssertEqual(checked, 5, "Every fixture expectation ran")
        let account = try await runCases(of: "account_prompt")
        XCTAssertEqual(account, 6, "Every account prompt expectation ran")
    }

    func testSignOutRequiresTheLatestTapAndIsNeverAnAutomaticPrompt() async throws {
        let checked = try await runCases(of: "sign_out_prompt")
        XCTAssertEqual(checked, 4)
        let queries = try TelevisionWrappedQueries()
        let log = try LocalAnalytics(path: ":memory:")
        let missing = try await queries.signOutPrompt(from: log)
        XCTAssertNil(missing)

        // The clock moved back. Insertion order still identifies the latest action.
        let now = Date()
        try await log.logEvent("app_launch", occurredAt: now)
        try await log.logEvent("sign_out_requested", occurredAt: now.addingTimeInterval(-60))
        let pending = try await queries.signOutPrompt(from: log)
        let prompt = try XCTUnwrap(pending)
        XCTAssertEqual(prompt.id, "sign_out")
        let automatic = try await queries.featurePrompt(from: log)
        XCTAssertNil(automatic)
        let rows = try await log.read(prompt.triggerSQL, parameters: [
            "start": .real(0), "end": .real(TelevisionWrappedQueries.allTimeEnd.timeIntervalSince1970),
            "fallback_offset": .integer(0),
        ])
        XCTAssertEqual(rows.first?["id"].string, prompt.id)
        XCTAssertEqual(rows.first?["activity"].string, prompt.activity)

        try await log.logEvent("app_launch", occurredAt: now.addingTimeInterval(-120))
        let stale = try await queries.signOutPrompt(from: log)
        XCTAssertNil(stale)
    }

    func testPromptSQLShowsOnlyTheUsernameRuleEvenAfterRepeatedPlaybackTaps() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        for event in ["app_launch", "app_launch", "follow_show", "follow_show", "play_pause", "play_pause", "play_pause"] {
            try await log.logEvent(event)
        }
        let queries = try TelevisionWrappedQueries()
        let first = try await queries.featurePrompt(from: log)
        let account = try XCTUnwrap(first)
        let next = try await queries.featurePrompt(from: log, excluding: [account.id])
        XCTAssertEqual(account.id, "account_username")
        XCTAssertNil(next)
        XCTAssertFalse(account.triggerSQL.localizedCaseInsensitiveContains("bluetooth"))
        XCTAssertFalse(account.triggerSQL.localizedCaseInsensitiveContains("flic"))

        let rows = try await log.read(account.triggerSQL, parameters: [
            "start": .real(0), "end": .real(TelevisionWrappedQueries.allTimeEnd.timeIntervalSince1970),
            "limit": .integer(2),
        ])
        XCTAssertEqual(rows.compactMap { $0["id"].string }, [account.id])
        XCTAssertEqual(rows.compactMap { $0["reason"].string }, [account.reason])
    }

    func testSecondLaunchCanCompleteTheRuleAndAnAppearanceSurvivesRelaunch() async throws {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: database) }
        let queries = try TelevisionWrappedQueries()
        do {
            let log = try LocalAnalytics(path: database.path)
            try await log.logEvent("app_launch")
            for _ in 0..<4 { try await log.logEvent("follow_show") }
            let pending = try await queries.featurePrompt(from: log)
            XCTAssertNil(pending)
        }
        do {
            let log = try LocalAnalytics(path: database.path)
            try await log.logEvent("app_launch")
            let pending = try await queries.featurePrompt(from: log)
            let prompt = try XCTUnwrap(pending)
            XCTAssertEqual(prompt.id, "account_username")
            XCTAssertEqual(prompt.reason, "This tip appears after 2 app launches and 2 show follows.")
            XCTAssertEqual(prompt.activity, "On this device · 2 launches · 4 show follows")
            try await log.logEvent("feature_prompt_shown", parameters: ["prompt_id": .string(prompt.id)])
        }
        let log = try LocalAnalytics(path: database.path)
        try await log.logEvent("app_launch")
        try await log.logEvent("play_pause")
        let pending = try await queries.featurePrompt(from: log)
        XCTAssertNil(pending)
        let periods = try await queries.periods(from: log, now: Date(), calendar: .current)
        XCTAssertTrue(periods.isEmpty, "Discovery events alone do not count as watching anything")
    }

    func testAffinitySignalsMapTheLogsRows() async throws {
        let analytics = try await WrappedFixture.load("affinities").makeLog()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = WrappedFixture.LocalTime(at: "2026-03-31 21:00:00", offset: 0).date

        let signals = try await TelevisionWrappedQueries().affinitySignals(from: analytics, now: now, calendar: calendar)

        XCTAssertEqual(signals.map(\.kind), [.after, .after, .after, .thin])
        XCTAssertEqual(signals.map(\.itemName), ["Ocean Waves", "Bob's Burgers", "Parks and Recreation", "30 Rock"])
        let ocean = signals[0]
        XCTAssertEqual(ocean.itemType, .file)
        XCTAssertEqual(ocean.becauseName, "Rain Sounds")
        XCTAssertEqual(ocean.becauseKind, "audio")
        XCTAssertEqual(ocean.support, 2)
        XCTAssertEqual(ocean.confidence, 2.0 / 7, accuracy: 1e-9)
        XCTAssertEqual(ocean.lift, (2.0 / 7) / (2.0 / 25), accuracy: 1e-9)
        let bobs = signals[1]
        XCTAssertEqual(bobs.becauseType, .series)
        XCTAssertEqual(bobs.score, 0.2, accuracy: 1e-9, "The Office was last played six days ago: 0.7")
        XCTAssertEqual(bobs.season, 1)
        XCTAssertEqual(bobs.episode, 4)
        XCTAssertEqual(bobs.finished, true)
        XCTAssertNil(signals[3].becauseName)
    }

    func testFrecencySignalsMapTheLogsRows() async throws {
        let analytics = try await WrappedFixture.load("suggestions").makeLog()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -25_200))
        let now = WrappedFixture.LocalTime(at: "2026-03-12 22:30:00", offset: -25_200).date

        let signals = try await TelevisionWrappedQueries().frecencySignals(from: analytics, now: now, calendar: calendar)

        XCTAssertEqual(signals.map(\.itemName), ["The Office", "Rain Sounds", "Parks and Recreation", "Clip"])
        XCTAssertEqual(signals.map(\.isUsualNow), [true, true, false, false])
        XCTAssertEqual(signals[0].score, 305, accuracy: 1e-9)
        XCTAssertEqual(signals[0].starts, 4)
        XCTAssertEqual(signals.map(\.days), [4, 2, 1, 1])
        XCTAssertEqual(signals[0].episode, 3)
        XCTAssertEqual(signals[0].finished, false)
        XCTAssertEqual(signals[1].itemType, .file)
        XCTAssertEqual(signals[1].mediaKind, "audio")
        XCTAssertNil(signals[1].finished)
    }

    /// Runs each case of Fixtures/`fixtureName`.json and returns how many result sets it checked.
    func runCases(of fixtureName: String) async throws -> Int {
        let fixture = try WrappedFixture.load(fixtureName)
        let analytics = try await fixture.makeLog()
        let queries = try TelevisionWrappedQueries()
        var checked = 0
        for testCase in fixture.cases {
            for (name, expectedRows) in testCase.expected.sorted(by: { $0.key < $1.key }) {
                let context = "\(testCase.name) / \(name)"
                let rows = try await queries.rows(
                    name, from: analytics, start: testCase.start?.date, end: testCase.end?.date,
                    fallbackOffset: testCase.fallbackOffset, today: testCase.today, limit: testCase.limit
                )
                XCTAssertEqual(rows.count, expectedRows.count, context)
                for (index, (row, expected)) in zip(rows, expectedRows).enumerated() {
                    XCTAssertEqual(Set(row.columns), Set(expected.keys), "\(context) row \(index)")
                    for (column, value) in expected {
                        XCTAssertTrue(value.matches(row[column]),
                                      "\(context) row \(index) \(column): \(row[column]), expected \(value)")
                    }
                }
                checked += 1
            }
        }
        return checked
    }

    func testSuggestionsMapTheLogsRows() async throws {
        let analytics = try await WrappedFixture.load("suggestions").makeLog()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -25_200))
        let now = WrappedFixture.LocalTime(at: "2026-03-12 22:30:00", offset: -25_200).date
        let queries = try TelevisionWrappedQueries()

        let signals = try await queries.watchSignals(from: analytics, now: now, calendar: calendar, limit: 5)
        XCTAssertEqual(signals.map(\.reason), [.resume, .resume, .resume, .next, .next])
        XCTAssertEqual(signals[0], TelevisionWatchSignal(
            reason: .resume, seriesName: "The Office", season: 1, episode: 3, mediaKind: "video",
            lastAt: WrappedFixture.LocalTime(at: "2026-03-11 22:20:00", offset: -25_200).date, finished: false
        ))
        XCTAssertEqual(signals[3].episode, 2, "The next episode follows the last one finished")
        XCTAssertEqual(signals[3].finished, true)

        let played = try await queries.playedItems(from: analytics, now: now, calendar: calendar)
        XCTAssertEqual(played, TelevisionPlayedItems(seriesNames: ["The Office", "Parks and Recreation"],
                                                     fileTitles: ["Rain Sounds", "Clip"]))

        let history = try await queries.searchHistory(from: analytics, now: now, calendar: calendar)
        XCTAssertEqual(history.map(\.term), ["office", "harbor"])
        XCTAssertEqual(history.map(\.uses), [2, 1])
        XCTAssertEqual(history.map(\.foundSaid), [true, nil])
    }

    func testReportsCoverEachLocalYearWithActivityThenAllTime() async throws {
        let analytics = try await WrappedFixture.load().makeLog()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = WrappedFixture.LocalTime(at: "2026-03-12 12:00:00", offset: -25_200).date

        let reports = try await TelevisionWrappedQueries().reports(from: analytics, now: now, calendar: calendar)

        XCTAssertEqual(reports.map(\.period.title), ["2026", "2025", "All time"])
        XCTAssertEqual(reports.map(\.sortIndex), [0, 1, 2])
        let year = reports[0]
        XCTAssertEqual(year.period.start, WrappedFixture.LocalTime(at: "2026-01-01 00:00:00", offset: -28_800).date)
        XCTAssertEqual(year.plays, 8)
        XCTAssertEqual(year.watchedSeconds, 6_480)
        XCTAssertEqual(year.listenedSeconds, 5_400)
        XCTAssertEqual(year.topSeries.map(\.seriesName), ["The Office", "Parks and Recreation"])
        XCTAssertEqual(year.topTitles.first?.title, "Rain Sounds")
        XCTAssertEqual(year.topTitles.first?.mediaKind, "audio")
        XCTAssertEqual(year.topTitles.first?.itemType, .file)
        XCTAssertEqual(year.topTitles[1].season, 1)
        XCTAssertEqual(year.currentStreakDays, 3)
        XCTAssertEqual(year.usualBedtimeMinute, 22 * 60 + 45)
        XCTAssertEqual(year.favouriteHour, 0)
        XCTAssertEqual(year.binges.map(\.episodes), [3])
        XCTAssertEqual(year.searches.map(\.term), ["office", "Parks"])
        XCTAssertEqual(year.seriesPairs.map(\.toSeries), ["The Office"])
        XCTAssertFalse(year.isEmpty)
        XCTAssertEqual(reports[1].currentStreakDays, 0, "A past year's streak is not current")
        XCTAssertEqual(reports[2].plays, 10)
        XCTAssertNil(reports[2].period.start)
    }

    func testAnEmptyLogHasNoPeriodsAndNoReports() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.logEvent("filter_apply", parameters: ["filter_name": .string("another app")])
        let queries = try TelevisionWrappedQueries()
        let periods = try await queries.periods(from: analytics, now: Date(), calendar: .current)
        let reports = try await queries.reports(from: analytics, now: Date(), calendar: .current)
        XCTAssertTrue(periods.isEmpty)
        XCTAssertTrue(reports.isEmpty)
    }

    func testAnEmptyPeriodReportsZerosAndNoRankings() async throws {
        let analytics = try await WrappedFixture.load().makeLog()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let period = try XCTUnwrap(TelevisionWrappedPeriod.year(2024, calendar: calendar))

        let report = try await TelevisionWrappedQueries().report(
            for: period, sortIndex: 0, from: analytics, now: Date(), calendar: calendar
        )

        XCTAssertTrue(report.isEmpty)
        XCTAssertEqual(report.activeDays, 0)
        XCTAssertNil(report.usualBedtimeMinute)
        XCTAssertNil(report.firstPlayedAt)
        XCTAssertTrue(report.topSeries.isEmpty && report.topTitles.isEmpty && report.binges.isEmpty)
    }

    func testLocalDateUsesTheCalendarsTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
        let instant = WrappedFixture.LocalTime(at: "2026-03-12 20:00:00", offset: 0).date
        XCTAssertEqual(TelevisionWrappedQueries.localDate(instant, calendar: calendar), "2026-03-13")
    }
}

/// The shared fixture file. A local time of {at, offset} is the instant whose
/// local wall clock reads `at` at UTC offset `offset` seconds.
struct WrappedFixture: Decodable {
    struct LocalTime: Decodable, CustomStringConvertible {
        let at: String
        let offset: Int

        var date: Date {
            let parts = at.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let wallClock = utc.date(from: DateComponents(
                year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5]
            ))!
            return wallClock.addingTimeInterval(TimeInterval(-offset))
        }

        var description: String { "\(at) at \(offset)" }
    }

    enum Value: Decodable, CustomStringConvertible {
        case null
        case int(Int)
        case double(Double)
        case string(String)
        case time(LocalTime)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Int.self) {
                self = .int(value)
            } else if let value = try? container.decode(Double.self) {
                self = .double(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else {
                self = .time(try container.decode(LocalTime.self))
            }
        }

        func matches(_ actual: AnalyticsValue) -> Bool {
            switch self {
            case .null: return actual == .null
            case let .int(value): return actual.double.map { abs($0 - Double(value)) < 1e-6 } ?? false
            case let .double(value): return actual.double.map { abs($0 - value) < 1e-6 } ?? false
            case let .string(value): return actual == .text(value)
            case let .time(value):
                return actual.double.map { abs($0 - value.date.timeIntervalSince1970) < 1e-6 } ?? false
            }
        }

        var parameter: AnalyticsParameter? {
            switch self {
            case let .int(value): return .int(value)
            case let .double(value): return .double(value)
            case let .string(value): return .string(value)
            case .null, .time: return nil
            }
        }

        var description: String {
            switch self {
            case .null: return "null"
            case let .int(value): return String(value)
            case let .double(value): return String(value)
            case let .string(value): return "\"\(value)\""
            case let .time(value): return value.description
            }
        }
    }

    struct Event: Decodable {
        let local: String
        let utcOffset: Int
        let name: String
        let parameters: [String: Value]
        let recordOffset: Bool?

        enum CodingKeys: String, CodingKey {
            case local, name, parameters
            case utcOffset = "utc_offset"
            case recordOffset = "record_offset"
        }
    }

    struct Case: Decodable {
        let name: String
        let start: LocalTime?
        let end: LocalTime?
        let fallbackOffset: Int
        let today: String
        let limit: Int
        let expected: [String: [[String: Value]]]

        enum CodingKeys: String, CodingKey {
            case name, start, end, today, limit, expected
            case fallbackOffset = "fallback_offset"
        }
    }

    let events: [Event]
    let cases: [Case]

    static func load(_ name: String = "wrapped") throws -> WrappedFixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(WrappedFixture.self, from: Data(contentsOf: url))
    }

    /// An in-memory log holding the fixture's events, written by LocalAnalytics.
    func makeLog() async throws -> LocalAnalytics {
        let analytics = try LocalAnalytics(path: ":memory:")
        for event in events {
            var parameters = event.parameters.compactMapValues(\.parameter)
            if event.recordOffset != false { parameters["utc_offset"] = .int(event.utcOffset) }
            let occurredAt = LocalTime(at: event.local, offset: event.utcOffset).date
            try await analytics.logEvent(event.name, parameters: parameters, occurredAt: occurredAt)
        }
        return analytics
    }
}
