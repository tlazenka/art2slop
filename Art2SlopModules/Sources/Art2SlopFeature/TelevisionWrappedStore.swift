import Combine
import Foundation
import LocalAnalytics
import os
import SwiftData
import Art2SlopWrapped

/// One Wrapped period as the SQL last computed it. SwiftData holds these so
/// the Wrapped screen can observe them with @Query. The analytics log in
/// SQLite stays the source: TelevisionWrappedStore rewrites them from it.
@Model final class WrappedPeriodRecord {
    @Attribute(.unique) var key: String
    var title: String = ""
    var sortIndex: Int = 0
    var refreshedAt: Date = Date.distantPast
    var plays: Int = 0
    var episodePlays: Int = 0
    var filePlays: Int = 0
    var finishes: Int = 0
    var watchedSeconds: Double = 0
    var listenedSeconds: Double = 0
    var seriesCount: Int = 0
    var searchCount: Int = 0
    var firstPlayedAt: Date?
    var lastPlayedAt: Date?
    var activeDays: Int = 0
    var longestStreakDays: Int = 0
    /// Local dates, yyyy-MM-dd.
    var longestStreakStart: String?
    var longestStreakEnd: String?
    var currentStreakDays: Int = 0
    var lateNights: Int = 0
    var latePlays: Int = 0
    /// Minutes after local midnight.
    var usualBedtimeMinute: Int?
    var favouriteHour: Int?
    var favouriteHourPlays: Int = 0

    init(key: String) {
        self.key = key
    }

    var totalSeconds: Double { watchedSeconds + listenedSeconds }

    func update(from report: TelevisionWrappedReport, refreshedAt: Date) {
        title = report.period.title
        sortIndex = report.sortIndex
        self.refreshedAt = refreshedAt
        plays = report.plays
        episodePlays = report.episodePlays
        filePlays = report.filePlays
        finishes = report.finishes
        watchedSeconds = report.watchedSeconds
        listenedSeconds = report.listenedSeconds
        seriesCount = report.seriesCount
        searchCount = report.searchCount
        firstPlayedAt = report.firstPlayedAt
        lastPlayedAt = report.lastPlayedAt
        activeDays = report.activeDays
        longestStreakDays = report.longestStreakDays
        longestStreakStart = report.longestStreakStart
        longestStreakEnd = report.longestStreakEnd
        currentStreakDays = report.currentStreakDays
        lateNights = report.lateNights
        latePlays = report.latePlays
        usualBedtimeMinute = report.usualBedtimeMinute
        favouriteHour = report.favouriteHour
        favouriteHourPlays = report.favouriteHourPlays
    }
}

/// The lists in a Wrapped period.
enum WrappedCategory: String, CaseIterable {
    case series, title, binge, search, pair
}

/// One row of a Wrapped list, such as a top series or a binge.
@Model final class WrappedRankingRecord {
    var periodKey: String = ""
    /// A WrappedCategory raw value.
    var category: String = ""
    /// From 1, within the period and category.
    var rank: Int = 0
    var title: String = ""
    var subtitle: String?
    /// "video" or "audio" for a title.
    var kind: String?
    /// Plays, episodes in a row, searches or transitions.
    var count: Int = 0
    /// Finishes, for series and titles.
    var secondaryCount: Int = 0
    var seconds: Double = 0
    var date: Date?

    init(periodKey: String, category: WrappedCategory, rank: Int, title: String, subtitle: String? = nil,
         kind: String? = nil, count: Int, secondaryCount: Int = 0, seconds: Double = 0, date: Date? = nil) {
        self.periodKey = periodKey
        self.category = category.rawValue
        self.rank = rank
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.count = count
        self.secondaryCount = secondaryCount
        self.seconds = seconds
        self.date = date
    }

    static func records(for report: TelevisionWrappedReport) -> [WrappedRankingRecord] {
        let key = report.period.key
        var records: [WrappedRankingRecord] = []
        for (index, series) in report.topSeries.enumerated() {
            records.append(.init(periodKey: key, category: .series, rank: index + 1, title: series.seriesName,
                                 count: series.plays, secondaryCount: series.finishes, seconds: series.seconds))
        }
        for (index, item) in report.topTitles.enumerated() {
            let isEpisode = item.itemType == .episode
            let code = isEpisode ? item.season.flatMap { season in
                item.episode.map { String(format: "S%02dE%02d", season, $0) }
            } : nil
            records.append(.init(periodKey: key, category: .title, rank: index + 1,
                                 title: isEpisode ? (item.seriesName ?? item.title) : item.title,
                                 subtitle: code, kind: item.mediaKind, count: item.plays,
                                 secondaryCount: item.finishes, seconds: item.seconds))
        }
        for (index, binge) in report.binges.enumerated() {
            records.append(.init(periodKey: key, category: .binge, rank: index + 1, title: binge.seriesName,
                                 count: binge.episodes, date: binge.startedAt))
        }
        for (index, search) in report.searches.enumerated() {
            records.append(.init(periodKey: key, category: .search, rank: index + 1, title: search.term,
                                 count: search.uses, date: search.lastUsedAt))
        }
        for (index, pair) in report.seriesPairs.enumerated() {
            records.append(.init(periodKey: key, category: .pair, rank: index + 1, title: pair.fromSeries,
                                 subtitle: pair.toSeries, count: pair.transitions))
        }
        return records
    }
}

/// Keeps Wrapped's SwiftData snapshot in step with the analytics log. A
/// refresh runs the Wrapped SQL on the log's actor, off the main actor, then
/// writes the results through the container's main context, which the Wrapped
/// screen observes. There are no migrations: the store only holds results
/// that can be computed again, so one written by another schema is replaced.
@MainActor
final class TelevisionWrappedStore: ObservableObject {
    static let schema = Schema([WrappedPeriodRecord.self, WrappedRankingRecord.self])

    let container: ModelContainer
    private let analytics: LocalAnalytics
    private let queries: TelevisionWrappedQueries
    private let refreshDelay: Duration
    private let now: () -> Date
    private let calendar: () -> Calendar
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Wrapped")
    private var refreshTask: Task<Void, Never>?
    private var scheduledRefresh: Task<Void, Never>?
    private var retired = false

    @Published private(set) var isRefreshing = false
    @Published private(set) var failure: String?

    init(
        container: ModelContainer,
        analytics: LocalAnalytics,
        queries: TelevisionWrappedQueries,
        refreshDelay: Duration = .seconds(1),
        now: @escaping () -> Date = { Date() },
        calendar: @escaping () -> Calendar = { Calendar.current }
    ) {
        self.container = container
        self.analytics = analytics
        self.queries = queries
        self.refreshDelay = refreshDelay
        self.now = now
        self.calendar = calendar
    }

    /// A store at `url`, or in memory when `url` is nil (tests and previews).
    static func makeContainer(at url: URL?) throws -> ModelContainer {
        guard let url else {
            return try ModelContainer(for: schema, configurations: [
                ModelConfiguration("TelevisionWrapped", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none),
            ])
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuration = ModelConfiguration("TelevisionWrapped", schema: schema, url: url, cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            // Everything in it is recomputed from the log, so replace it.
            for suffix in ["", "-shm", "-wal"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
            return try ModelContainer(for: schema, configurations: [configuration])
        }
    }

    /// Runs the queries and rewrites the snapshot. Overlapping calls run in turn.
    func refresh() async {
        guard !retired else { return }
        let previous = refreshTask
        let task = Task { [weak self] in
            await previous?.value
            await self?.performRefresh()
        }
        refreshTask = task
        await task.value
    }

    /// One refresh after a burst of events, such as play time and a finish.
    func scheduleRefresh() {
        guard !retired else { return }
        scheduledRefresh?.cancel()
        let delay = refreshDelay
        scheduledRefresh = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func stopForSignOut() async {
        retired = true
        scheduledRefresh?.cancel()
        refreshTask?.cancel()
        await refreshTask?.value
    }

    /// Test barrier: the scheduled refresh, if any, and everything before it.
    func flushScheduledRefresh() async {
        await scheduledRefresh?.value
        await refreshTask?.value
    }

    private func performRefresh() async {
        guard !retired else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let date = now()
            let reports = try await queries.reports(from: analytics, now: date, calendar: calendar())
            guard !retired else { return }
            try apply(reports, refreshedAt: date)
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            logger.error("Wrapped refresh failed: \(String(describing: error), privacy: .private)")
            failure = "Wrapped could not be updated. Pull down to try again."
        }
    }

    /// Replaces the snapshot with `reports` in one save. A period keeps its
    /// record, so a view showing it updates in place.
    func apply(_ reports: [TelevisionWrappedReport], refreshedAt: Date) throws {
        let context = container.mainContext
        let reported = Set(reports.map(\.period.key))
        var kept: [String: WrappedPeriodRecord] = [:]
        for record in try context.fetch(FetchDescriptor<WrappedPeriodRecord>()) {
            if reported.contains(record.key), kept[record.key] == nil {
                kept[record.key] = record
            } else {
                context.delete(record)
            }
        }
        for report in reports {
            let record: WrappedPeriodRecord
            if let existing = kept[report.period.key] {
                record = existing
            } else {
                record = WrappedPeriodRecord(key: report.period.key)
                context.insert(record)
            }
            record.update(from: report, refreshedAt: refreshedAt)
        }
        for ranking in try context.fetch(FetchDescriptor<WrappedRankingRecord>()) {
            context.delete(ranking)
        }
        for report in reports {
            for ranking in WrappedRankingRecord.records(for: report) {
                context.insert(ranking)
            }
        }
        try context.save()
    }
}
