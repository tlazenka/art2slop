import Foundation
import LocalAnalytics

/// A row of suggest_watch.sql: an item the log suggests going on with, and
/// why. An episode is named by series, season and episode, and a file by its
/// title, as the app records them (each at most 100 characters).
public struct TelevisionWatchSignal: Equatable, Sendable {
    public enum Reason: String, Sendable {
        /// Started since it was last finished.
        case resume
        /// The series' most recently finished episode, for the one after it.
        case next
    }

    public let reason: Reason
    /// Set for an episode.
    public let seriesName: String?
    public let season: Int?
    public let episode: Int?
    /// Set for a file.
    public let mediaTitle: String?
    /// audio or video, where the log recorded it.
    public let mediaKind: String?
    /// When it was last started, or for next, when the episode was finished.
    public let lastAt: Date
    /// Whether the episode was finished since it was last started.
    public let finished: Bool?

    public init(reason: Reason, seriesName: String? = nil, season: Int? = nil, episode: Int? = nil,
                mediaTitle: String? = nil, mediaKind: String? = nil, lastAt: Date, finished: Bool? = nil) {
        self.reason = reason
        self.seriesName = seriesName
        self.season = season
        self.episode = episode
        self.mediaTitle = mediaTitle
        self.mediaKind = mediaKind
        self.lastAt = lastAt
        self.finished = finished
    }
}

/// A series or a file, as suggest_frecency.sql and suggest_affinities.sql
/// name them: by series name, or by file title, as logged.
public enum TelevisionLoggedItemType: String, Sendable {
    case series, file
}

/// A row of suggest_frecency.sql: how often and how recently an item was
/// started by hand, weighted towards this time of day.
public struct TelevisionFrecencySignal: Equatable, Sendable {
    public let itemType: TelevisionLoggedItemType
    public let itemName: String
    /// audio or video for a file, where the log recorded it.
    public let mediaKind: String?
    /// Firefox's original frecency buckets, weighted by time of day.
    public let score: Double
    /// The share of the score from starts within an hour of this time of day.
    public let nearby: Double
    public let starts: Int
    /// Local days with a start.
    public let days: Int
    public let lastAt: Date
    /// For a series, its latest episode started, and whether that was finished.
    public let season: Int?
    public let episode: Int?
    public let finished: Bool?

    /// Most of its score is from around this time of day.
    public var isUsualNow: Bool { nearby >= 0.5 }

    public init(itemType: TelevisionLoggedItemType, itemName: String, mediaKind: String? = nil, score: Double,
                nearby: Double = 0, starts: Int = 1, days: Int = 1, lastAt: Date, season: Int? = nil,
                episode: Int? = nil, finished: Bool? = nil) {
        self.itemType = itemType
        self.itemName = itemName
        self.mediaKind = mediaKind
        self.score = score
        self.nearby = nearby
        self.starts = starts
        self.days = days
        self.lastAt = lastAt
        self.season = season
        self.episode = episode
        self.finished = finished
    }
}

/// What suggest_played.sql found played over all time: series by name and
/// files by title. Anything else in the library has never been played.
public struct TelevisionPlayedItems: Equatable, Sendable {
    public var seriesNames: Set<String>
    public var fileTitles: Set<String>

    public init(seriesNames: Set<String> = [], fileTitles: Set<String> = []) {
        self.seriesNames = seriesNames
        self.fileTitles = fileTitles
    }
}

/// A row of suggest_searches.sql: a term searched for before.
public struct TelevisionSearchHistoryEntry: Equatable, Sendable {
    public let term: String
    public let uses: Int
    public let lastUsedAt: Date
    /// Whether its latest search found something said; nil where that search
    /// did not record its counts.
    public let foundSaid: Bool?

    public init(term: String, uses: Int, lastUsedAt: Date, foundSaid: Bool? = nil) {
        self.term = term
        self.uses = uses
        self.lastUsedAt = lastUsedAt
        self.foundSaid = foundSaid
    }
}

/// A row of suggest_affinities.sql: an item often played after one played
/// lately, or an item played lately that nothing follows often enough yet.
public struct TelevisionAffinitySignal: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// A candidate, with the anchor it follows.
        case after
        /// An anchor that nothing follows often enough yet.
        case thin
    }

    public let kind: Kind
    public let itemType: TelevisionLoggedItemType
    /// A series' name or a file's title, as logged (at most 100 characters).
    public let itemName: String
    /// The candidate's confidences after the anchors, each weighed by how
    /// recently its anchor was played.
    public let score: Double
    /// The item played lately that this follows, with the most weight.
    public let becauseType: TelevisionLoggedItemType?
    public let becauseName: String?
    /// audio or video for a file anchor, where the log recorded it.
    public let becauseKind: String?
    /// Times the candidate followed its anchor.
    public let support: Int
    /// Of the anchor's runs, the share that the candidate followed.
    public let confidence: Double
    /// The confidence over the candidate's share of all runs.
    public let lift: Double
    /// For a series candidate, its latest episode started, and whether that
    /// was finished.
    public let season: Int?
    public let episode: Int?
    public let finished: Bool?
    /// When the anchor was last started.
    public let lastAt: Date

    public init(kind: Kind, itemType: TelevisionLoggedItemType, itemName: String, score: Double = 0,
                becauseType: TelevisionLoggedItemType? = nil, becauseName: String? = nil, becauseKind: String? = nil,
                support: Int = 0, confidence: Double = 0, lift: Double = 0, season: Int? = nil, episode: Int? = nil,
                finished: Bool? = nil, lastAt: Date) {
        self.kind = kind
        self.itemType = itemType
        self.itemName = itemName
        self.score = score
        self.becauseType = becauseType
        self.becauseName = becauseName
        self.becauseKind = becauseKind
        self.support = support
        self.confidence = confidence
        self.lift = lift
        self.season = season
        self.episode = episode
        self.finished = finished
        self.lastAt = lastAt
    }
}

extension TelevisionWrappedQueries {
    /// Items by frecency over the log's last `days`, weighted towards the
    /// time of day of `now`: at most `limit`, the highest score first. The
    /// default leaves room for items Up Next takes for another reason or
    /// leaves out as played on one day only.
    public func frecencySignals(
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        days: Int = 180,
        limit: Int = 12
    ) async throws -> [TelevisionFrecencySignal] {
        try await rows(
            "suggest_frecency", from: analytics, start: now.addingTimeInterval(-Double(days) * 86_400), end: now,
            fallbackOffset: calendar.timeZone.secondsFromGMT(for: now),
            today: Self.localDate(now, calendar: calendar), limit: limit
        ).compactMap { row in
            guard let itemType = row["item_type"].string.flatMap(TelevisionLoggedItemType.init(rawValue:)),
                  let name = row["item_name"].string, let score = row["score"].double,
                  let last = row["last_at"].double else { return nil }
            return TelevisionFrecencySignal(
                itemType: itemType, itemName: name, mediaKind: row["media_kind"].string, score: score,
                nearby: row["nearby"].double ?? 0, starts: row["starts"].int ?? 0, days: row["days"].int ?? 0,
                lastAt: Date(timeIntervalSince1970: last), season: row["season"].int, episode: row["episode"].int,
                finished: row["finished"].int.map { $0 != 0 }
            )
        }
    }

    /// Items often played after what was played in the 14 days before
    /// `now`, learned from the sessions of the log's last `days`, and the
    /// items played lately that nothing follows often enough yet: at most
    /// `limit` of each.
    public func affinitySignals(
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        days: Int = 180,
        limit: Int = 3
    ) async throws -> [TelevisionAffinitySignal] {
        try await rows(
            "suggest_affinities", from: analytics, start: now.addingTimeInterval(-Double(days) * 86_400), end: now,
            fallbackOffset: calendar.timeZone.secondsFromGMT(for: now),
            today: Self.localDate(now, calendar: calendar), limit: limit
        ).compactMap { row in
            guard let kind = row["kind"].string.flatMap(TelevisionAffinitySignal.Kind.init(rawValue:)),
                  let itemType = row["item_type"].string.flatMap(TelevisionLoggedItemType.init(rawValue:)),
                  let name = row["item_name"].string, let last = row["last_at"].double else { return nil }
            return TelevisionAffinitySignal(
                kind: kind, itemType: itemType, itemName: name, score: row["score"].double ?? 0,
                becauseType: row["because_type"].string.flatMap(TelevisionLoggedItemType.init(rawValue:)),
                becauseName: row["because_name"].string, becauseKind: row["because_kind"].string,
                support: row["support"].int ?? 0, confidence: row["confidence"].double ?? 0,
                lift: row["lift"].double ?? 0, season: row["season"].int, episode: row["episode"].int,
                finished: row["finished"].int.map { $0 != 0 }, lastAt: Date(timeIntervalSince1970: last)
            )
        }
    }

    /// What to resume and the next episodes, from the log's last `days`: at
    /// most `limit` of each, in that order.
    public func watchSignals(
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        days: Int = 60,
        limit: Int = 3
    ) async throws -> [TelevisionWatchSignal] {
        try await rows(
            "suggest_watch", from: analytics, start: now.addingTimeInterval(-Double(days) * 86_400), end: now,
            fallbackOffset: calendar.timeZone.secondsFromGMT(for: now),
            today: Self.localDate(now, calendar: calendar), limit: limit
        ).compactMap { row in
            guard let reason = row["reason"].string.flatMap(TelevisionWatchSignal.Reason.init(rawValue:)),
                  let last = row["last_at"].double else { return nil }
            return TelevisionWatchSignal(
                reason: reason, seriesName: row["series_name"].string, season: row["season"].int,
                episode: row["episode"].int, mediaTitle: row["media_title"].string,
                mediaKind: row["media_kind"].string, lastAt: Date(timeIntervalSince1970: last),
                finished: row["finished"].int.map { $0 != 0 }
            )
        }
    }

    /// Every series and file the log has seen played, over all time.
    public func playedItems(
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        limit: Int = 100_000
    ) async throws -> TelevisionPlayedItems {
        var played = TelevisionPlayedItems()
        for row in try await rows(
            "suggest_played", from: analytics, start: nil, end: nil,
            fallbackOffset: calendar.timeZone.secondsFromGMT(for: now),
            today: Self.localDate(now, calendar: calendar), limit: limit
        ) {
            if let name = row["series_name"].string { played.seriesNames.insert(name) }
            if let title = row["media_title"].string { played.fileTitles.insert(title) }
        }
        return played
    }

    /// Terms searched for in the log's last `days`, the most recent first.
    public func searchHistory(
        from analytics: LocalAnalytics,
        now: Date,
        calendar: Calendar,
        days: Int = 90,
        limit: Int = 50
    ) async throws -> [TelevisionSearchHistoryEntry] {
        try await rows(
            "suggest_searches", from: analytics, start: now.addingTimeInterval(-Double(days) * 86_400),
            end: now, fallbackOffset: calendar.timeZone.secondsFromGMT(for: now),
            today: Self.localDate(now, calendar: calendar), limit: limit
        ).compactMap { row in
            guard let term = row["term"].string, let last = row["last_used_at"].double else { return nil }
            return TelevisionSearchHistoryEntry(
                term: term, uses: row["uses"].int ?? 0, lastUsedAt: Date(timeIntervalSince1970: last),
                foundSaid: row["found_said"].int.map { $0 != 0 }
            )
        }
    }
}
