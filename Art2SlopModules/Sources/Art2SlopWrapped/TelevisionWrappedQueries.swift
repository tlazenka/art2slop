import Foundation
import LocalAnalytics

/// One eligible feature and the rule and activity that explain it.
public struct TelevisionFeaturePrompt: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let message: String
    public let note: String?
    public let reason: String
    public let activity: String
    /// The statement that selected this prompt, with its named parameters intact.
    public let triggerSQL: String
}

/// Runs the SQL in Resources/Wrapped over art2slop's analytics
/// log for feature prompts, Wrapped reports and suggestions. This type
/// supplies parameters and maps rows. scripts/television_wrapped.py runs
/// the same queries against the same fixtures.
public struct TelevisionWrappedQueries: Sendable {
    public static let names = [
        "feature_prompt", "sign_out_prompt",
        "wrapped_years", "wrapped_summary", "wrapped_top_series", "wrapped_top_titles", "wrapped_streaks",
        "wrapped_bedtime", "wrapped_binges", "wrapped_top_searches", "wrapped_series_pairs",
        "suggest_watch", "suggest_played", "suggest_searches", "suggest_frecency", "suggest_affinities",
    ]
    /// The open end of all time, as the fixtures use: 2100-01-01.
    public static let allTimeEnd = Date(timeIntervalSince1970: 4_102_444_800)

    private let statements: [String: String]

    /// Loads the queries bundled with this module.
    public init() throws {
        try self.init(bundle: .module)
    }

    init(bundle: Bundle) throws {
        var statements: [String: String] = [:]
        for name in Self.names {
            guard let url = bundle.url(forResource: name, withExtension: "sql", subdirectory: "Wrapped") else {
                throw QueryError.missingQuery(name)
            }
            statements[name] = try String(contentsOf: url, encoding: .utf8)
        }
        self.statements = statements
    }

    public enum QueryError: Error, Equatable, LocalizedError {
        case missingQuery(String)

        public var errorDescription: String? {
            switch self {
            case let .missingQuery(name): return "The Wrapped query \(name) is missing."
            }
        }
    }

    /// One query's rows, with the parameters every Wrapped query takes.
    public func rows(
        _ name: String,
        from analytics: LocalAnalytics,
        start: Date?,
        end: Date?,
        fallbackOffset: Int,
        today: String,
        limit: Int
    ) async throws -> [AnalyticsRow] {
        try await execute(name, from: analytics, start: start, end: end,
                          fallbackOffset: fallbackOffset, today: today, limit: limit).rows
    }

    private func execute(
        _ name: String,
        from analytics: LocalAnalytics,
        start: Date?,
        end: Date?,
        fallbackOffset: Int,
        today: String,
        limit: Int
    ) async throws -> (sql: String, rows: [AnalyticsRow]) {
        guard let sql = statements[name] else { throw QueryError.missingQuery(name) }
        let rows = try await analytics.read(sql, parameters: [
            "start": .real(start?.timeIntervalSince1970 ?? 0),
            "end": .real((end ?? Self.allTimeEnd).timeIntervalSince1970),
            "fallback_offset": .integer(Int64(fallbackOffset)),
            "today": .text(today),
            "limit": .integer(Int64(limit)),
        ])
        return (sql, rows)
    }

    /// Ask for one extra candidate per excluded ID so an inapplicable tip
    /// (e.g. an account that already has a username) never blocks another rule.
    public func featurePrompt(
        from analytics: LocalAnalytics, excluding excluded: Set<String> = []
    ) async throws -> TelevisionFeaturePrompt? {
        try await prompt("feature_prompt", from: analytics, excluding: excluded)
    }

    /// Only Settings asks for this after logging a tap. A cancelled request
    /// never joins the queue of automatic feature suggestions.
    public func signOutPrompt(from analytics: LocalAnalytics) async throws -> TelevisionFeaturePrompt? {
        try await prompt("sign_out_prompt", from: analytics, excluding: [])
    }

    private func prompt(
        _ name: String, from analytics: LocalAnalytics, excluding excluded: Set<String>
    ) async throws -> TelevisionFeaturePrompt? {
        let (sql, rows) = try await execute(
            name, from: analytics, start: nil, end: nil, fallbackOffset: 0, today: "", limit: excluded.count + 1
        )
        guard let row = rows.first(where: { !excluded.contains($0["id"].string ?? "") }),
              let id = row["id"].string, let title = row["title"].string,
              let message = row["message"].string, let reason = row["reason"].string,
              let activity = row["activity"].string else { return nil }
        return TelevisionFeaturePrompt(
            id: id, title: title, message: message, note: row["note"].string,
            reason: reason, activity: activity, triggerSQL: sql
        )
    }

    /// The periods that have activity: each local year, newest first, then
    /// all time. Empty when the log has no plays, play time or searches.
    public func periods(from analytics: LocalAnalytics, now: Date, calendar: Calendar) async throws -> [TelevisionWrappedPeriod] {
        let years = try await rows("wrapped_years", from: analytics, start: nil, end: nil,
                                   fallbackOffset: calendar.timeZone.secondsFromGMT(for: now),
                                   today: Self.localDate(now, calendar: calendar), limit: 0)
            .compactMap { $0["year"].int }
        guard !years.isEmpty else { return [] }
        return years.compactMap { TelevisionWrappedPeriod.year($0, calendar: calendar) } + [.allTime]
    }

    /// Reports for every period with activity, in display order.
    public func reports(
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        limit: Int = 5
    ) async throws -> [TelevisionWrappedReport] {
        var reports: [TelevisionWrappedReport] = []
        for (index, period) in try await periods(from: analytics, now: now, calendar: calendar).enumerated() {
            try Task.checkCancellation()
            reports.append(try await report(for: period, sortIndex: index, from: analytics,
                                            now: now, calendar: calendar, limit: limit))
        }
        return reports
    }

    public func report(
        for period: TelevisionWrappedPeriod,
        sortIndex: Int,
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        limit: Int = 5
    ) async throws -> TelevisionWrappedReport {
        let offset = calendar.timeZone.secondsFromGMT(for: now)
        let today = Self.localDate(now, calendar: calendar)
        func run(_ name: String) async throws -> [AnalyticsRow] {
            try await rows(name, from: analytics, start: period.start, end: period.end,
                           fallbackOffset: offset, today: today, limit: limit)
        }
        let summary = try await run("wrapped_summary").first ?? AnalyticsRow(columns: [], values: [])
        let streaks = try await run("wrapped_streaks").first ?? AnalyticsRow(columns: [], values: [])
        let bedtime = try await run("wrapped_bedtime").first ?? AnalyticsRow(columns: [], values: [])
        let series = try await run("wrapped_top_series").compactMap { row -> TelevisionWrappedReport.Series? in
            guard let name = row["series_name"].string else { return nil }
            return .init(seriesName: name, plays: row["plays"].int ?? 0, finishes: row["finishes"].int ?? 0,
                         seconds: row["seconds"].double ?? 0)
        }
        let titles = try await run("wrapped_top_titles").compactMap { row -> TelevisionWrappedReport.Title? in
            guard let title = row["title"].string,
                  let itemType = row["item_type"].string.flatMap({ TelevisionWrappedReport.Title.ItemType(rawValue: $0) })
            else { return nil }
            return .init(title: title, itemType: itemType, seriesName: row["series_name"].string,
                         season: row["season"].int, episode: row["episode"].int,
                         mediaKind: row["media_kind"].string, plays: row["plays"].int ?? 0,
                         finishes: row["finishes"].int ?? 0, seconds: row["seconds"].double ?? 0)
        }
        let binges = try await run("wrapped_binges").compactMap { row -> TelevisionWrappedReport.Binge? in
            guard let name = row["series_name"].string, let started = row["started_at"].double,
                  let last = row["last_started_at"].double else { return nil }
            return .init(seriesName: name, episodes: row["episodes"].int ?? 0,
                         startedAt: Date(timeIntervalSince1970: started), lastStartedAt: Date(timeIntervalSince1970: last))
        }
        let searches = try await run("wrapped_top_searches").compactMap { row -> TelevisionWrappedReport.Search? in
            guard let term = row["term"].string, let last = row["last_used_at"].double else { return nil }
            return .init(term: term, uses: row["uses"].int ?? 0, lastUsedAt: Date(timeIntervalSince1970: last))
        }
        let pairs = try await run("wrapped_series_pairs").compactMap { row -> TelevisionWrappedReport.SeriesPair? in
            guard let from = row["from_series"].string, let to = row["to_series"].string else { return nil }
            return .init(fromSeries: from, toSeries: to, transitions: row["transitions"].int ?? 0)
        }
        return TelevisionWrappedReport(
            period: period,
            sortIndex: sortIndex,
            plays: summary["plays"].int ?? 0,
            episodePlays: summary["episode_plays"].int ?? 0,
            filePlays: summary["file_plays"].int ?? 0,
            finishes: summary["finishes"].int ?? 0,
            watchedSeconds: summary["watched_seconds"].double ?? 0,
            listenedSeconds: summary["listened_seconds"].double ?? 0,
            seriesCount: summary["series"].int ?? 0,
            searchCount: summary["searches"].int ?? 0,
            firstPlayedAt: summary["first_played_at"].double.map(Date.init(timeIntervalSince1970:)),
            lastPlayedAt: summary["last_played_at"].double.map(Date.init(timeIntervalSince1970:)),
            activeDays: streaks["active_days"].int ?? 0,
            longestStreakDays: streaks["longest_streak_days"].int ?? 0,
            longestStreakStart: streaks["longest_streak_start"].string,
            longestStreakEnd: streaks["longest_streak_end"].string,
            currentStreakDays: streaks["current_streak_days"].int ?? 0,
            lateNights: bedtime["late_nights"].int ?? 0,
            latePlays: bedtime["late_plays"].int ?? 0,
            usualBedtimeMinute: bedtime["usual_bedtime_minute"].int,
            favouriteHour: bedtime["favourite_hour"].int,
            favouriteHourPlays: bedtime["favourite_hour_plays"].int ?? 0,
            topSeries: series,
            topTitles: titles,
            binges: binges,
            searches: searches,
            seriesPairs: pairs
        )
    }

    /// yyyy-MM-dd for `date` in `calendar`'s time zone, as the SQL's :today.
    public static func localDate(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
