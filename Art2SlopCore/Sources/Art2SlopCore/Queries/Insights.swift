import Foundation

// Typed results of the named queries. The SQL files define every number; these
// types only name the columns.

public struct WrappedSummary: Equatable, Sendable {
    public let totalEvents: Int64
    public let activeDays: Int64
    public let listeningMilliseconds: Int64
    public let videosStarted: Int64
    public let videosCompleted: Int64
    public let distinctVideos: Int64
    public let sleepSessions: Int64
    public let searches: Int64
    public let firstEventMicroseconds: Int64?
    public let lastEventMicroseconds: Int64?
}

public struct WrappedSleep: Equatable, Sendable {
    public let nights: Int64
    public let longestStreakNights: Int64
    public let latestStreakNights: Int64
    /// Local minute of the day (0...1439), nil without sessions.
    public let medianBedtimeMinute: Int64?
}

public struct RankedMedia: Equatable, Sendable {
    public let mediaID: String
    public let title: String?
    public let listeningMilliseconds: Int64
    public let starts: Int64
}

public struct SearchTermUse: Equatable, Sendable {
    public let term: String
    public let uses: Int64
    public let lastUsedMicroseconds: Int64
}

public struct SleepMediaEffect: Equatable, Sendable {
    public let mediaID: String
    public let title: String?
    public let nights: Int64
    public let averageMinutesToSleep: Double
}

public struct SleepSessionRecord: Equatable, Sendable {
    public let sleepSessionID: String
    public let startMicroseconds: Int64
    public let endMicroseconds: Int64?
    public let endReason: String?
    public let itemsPlayed: Int64?
    public let listeningMilliseconds: Int64?
    public let onsetMicroseconds: Int64?
    public let minutesToSleep: Int64?
    public let onsetMediaID: String?
}

public struct NextAction: Equatable, Sendable {
    public let event: AnalyticsEventName
    public let occurrences: Int64
    public let occurrencesThisHour: Int64
    public let probability: Double
}

public struct WatchSuggestion: Equatable, Sendable {
    public enum Reason: String, Sendable {
        case resume
        case nextEpisode = "next_episode"
        case helpsYouSleep = "helps_you_sleep"
        case usualAtThisTime = "usual_at_this_time"
        case new
        case library
    }

    public let mediaID: String
    public let title: String
    public let score: Int64
    public let reason: Reason
}

public struct SearchSuggestion: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case history
        case media
    }

    public let kind: Kind
    public let mediaID: String?
    public let text: String
    public let detail: String
    public let relevance: Double
}

public struct NotificationCandidate: Equatable, Sendable {
    public let category: String
    public let candidateKey: String
    public let priority: Int64
    public let subjectID: String?
    public let variant: String
    public let detail: Int64?
}

/// Device context the notification rules may use. nil means unknown.
public struct DeviceContext: Equatable, Sendable {
    public var batteryPercent: Int?
    public var isCharging: Bool?

    public init(batteryPercent: Int? = nil, isCharging: Bool? = nil) {
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
    }
}

public struct QueueItem: Equatable, Sendable {
    public let position: Int64
    public let mediaID: String
    public let title: String
}

public struct LibraryItem: Equatable, Sendable {
    public let mediaID: String
    public let relativePath: String
    public let title: String
    public let seriesName: String?
    public let seasonNumber: Int64?
    public let episodeNumber: Int64?
    public let durationMilliseconds: Int64?
    public let probeStatus: String
    public let positionMilliseconds: Int64
    public let starts: Int64
    public let completions: Int64
    public let lastStartMicroseconds: Int64?
    public let hasTranscript: Bool
    public let summary: String?
}

extension TelevisionStore {
    public func wrapped(from start: Date, to end: Date) throws -> WrappedSummary {
        let row = try single(.wrappedSummary, period(start, end))
        return WrappedSummary(
            totalEvents: row["total_events"].int64 ?? 0,
            activeDays: row["active_days"].int64 ?? 0,
            listeningMilliseconds: row["listening_time_msec"].int64 ?? 0,
            videosStarted: row["videos_started"].int64 ?? 0,
            videosCompleted: row["videos_completed"].int64 ?? 0,
            distinctVideos: row["distinct_videos"].int64 ?? 0,
            sleepSessions: row["sleep_sessions"].int64 ?? 0,
            searches: row["searches"].int64 ?? 0,
            firstEventMicroseconds: row["first_event_us"].int64,
            lastEventMicroseconds: row["last_event_us"].int64
        )
    }

    public func wrappedSleep(from start: Date, to end: Date) throws -> WrappedSleep {
        let row = try single(.wrappedSleep, period(start, end))
        return WrappedSleep(
            nights: row["nights"].int64 ?? 0,
            longestStreakNights: row["longest_streak_nights"].int64 ?? 0,
            latestStreakNights: row["latest_streak_nights"].int64 ?? 0,
            medianBedtimeMinute: row["median_bedtime_minute"].int64
        )
    }

    public func topMedia(from start: Date, to end: Date, limit: Int = 5) throws -> [RankedMedia] {
        var parameters = period(start, end)
        parameters["limit"] = .integer(Int64(limit))
        return try fetch(.wrappedTopMedia, parameters).records.compactMap { row in
            guard let mediaID = row["media_id"].string else { return nil }
            return RankedMedia(mediaID: mediaID, title: row["title"].string,
                               listeningMilliseconds: row["listening_time_msec"].int64 ?? 0,
                               starts: row["starts"].int64 ?? 0)
        }
    }

    public func topSearches(from start: Date, to end: Date, limit: Int = 5) throws -> [SearchTermUse] {
        var parameters = period(start, end)
        parameters["limit"] = .integer(Int64(limit))
        return try fetch(.wrappedTopSearches, parameters).records.compactMap { row in
            guard let term = row["search_term"].string else { return nil }
            return SearchTermUse(term: term, uses: row["uses"].int64 ?? 0,
                                 lastUsedMicroseconds: row["last_used_us"].int64 ?? 0)
        }
    }

    public func fastestSleepMedia(from start: Date, to end: Date, minimumNights: Int = 2, limit: Int = 3) throws -> [SleepMediaEffect] {
        var parameters = period(start, end)
        parameters["minimum_nights"] = .integer(Int64(minimumNights))
        parameters["limit"] = .integer(Int64(limit))
        return try fetch(.wrappedFastestSleepMedia, parameters).records.compactMap { row in
            guard let mediaID = row["media_id"].string, let average = row["average_minutes_to_sleep"].double else { return nil }
            return SleepMediaEffect(mediaID: mediaID, title: row["title"].string,
                                    nights: row["nights"].int64 ?? 0, averageMinutesToSleep: average)
        }
    }

    public func sleepSessions(limit: Int = 30) throws -> [SleepSessionRecord] {
        try fetch(.sleepSessions, ["limit": .integer(Int64(limit))]).records.compactMap { row in
            guard let id = row["sleep_session_id"].string, let start = row["start_us"].int64 else { return nil }
            return SleepSessionRecord(
                sleepSessionID: id, startMicroseconds: start, endMicroseconds: row["end_us"].int64,
                endReason: row["end_reason"].string, itemsPlayed: row["items_played"].int64,
                listeningMilliseconds: row["listening_time_msec"].int64, onsetMicroseconds: row["onset_us"].int64,
                minutesToSleep: row["minutes_to_sleep"].int64, onsetMediaID: row["onset_media_id"].string
            )
        }
    }

    /// Likely next listener actions after `event` at this local hour.
    public func nextActions(after event: AnalyticsEventName, localHour: Int, limit: Int = 3) throws -> [NextAction] {
        try fetch(.nextActions, [
            "from_event": .text(event.rawValue), "local_hour": .integer(Int64(localHour)), "limit": .integer(Int64(limit)),
        ]).records.compactMap { row in
            guard let name = row["to_event"].string.flatMap(AnalyticsEventName.init(rawValue:)),
                  let probability = row["probability"].double else { return nil }
            return NextAction(event: name, occurrences: row["occurrences"].int64 ?? 0,
                              occurrencesThisHour: row["occurrences_this_hour"].int64 ?? 0, probability: probability)
        }
    }

    public func lastAction() throws -> AnalyticsEventName? {
        try fetch(.lastAction).values("event_name").first?.string.flatMap(AnalyticsEventName.init(rawValue:))
    }

    public func watchSuggestions(now: Date, timeZone: TimeZone, limit: Int = 10) throws -> [WatchSuggestion] {
        try fetch(.watchSuggestions, [
            "now_us": .integer(unixMicroseconds(now)),
            "tz_offset_seconds": .integer(Int64(timeZone.secondsFromGMT(for: now))),
            "limit": .integer(Int64(limit)),
        ]).records.compactMap { row in
            guard let mediaID = row["media_id"].string, let title = row["title"].string,
                  let reason = row["reason"].string.flatMap(WatchSuggestion.Reason.init(rawValue:)) else { return nil }
            return WatchSuggestion(mediaID: mediaID, title: title, score: row["score"].int64 ?? 0, reason: reason)
        }
    }

    /// Earlier searches and library matches for typed text; recent searches
    /// when the text has no letters or digits.
    public func searchSuggestions(for input: String, now: Date, limit: Int = 8) throws -> [SearchSuggestion] {
        let query = SearchQuery(input)
        guard let expression = query.ftsExpression else {
            return try fetch(.searchRecent, ["now_us": .integer(unixMicroseconds(now)), "limit": .integer(Int64(limit))])
                .records.compactMap { row in
                    guard let text = row["text"].string else { return nil }
                    return SearchSuggestion(kind: .history, mediaID: nil, text: text, detail: "Searched before",
                                            relevance: Double(row["uses"].int64 ?? 0))
                }
        }
        return try fetch(.searchSuggestions, [
            "fts_query": .text(expression), "like_prefix": .text(query.likePrefix),
            "now_us": .integer(unixMicroseconds(now)), "limit": .integer(Int64(limit)),
        ]).records.compactMap { row in
            guard let kind = row["kind"].string.flatMap(SearchSuggestion.Kind.init(rawValue:)),
                  let text = row["text"].string else { return nil }
            return SearchSuggestion(kind: kind, mediaID: row["media_id"].string, text: text,
                                    detail: row["detail"].string ?? "", relevance: row["relevance"].double ?? 0)
        }
    }

    public func notificationCandidates(now: Date, timeZone: TimeZone, context: DeviceContext) throws -> [NotificationCandidate] {
        guard let resource = SchemaManifest.defaultDocuments[NotificationPreferences.schemaID] else {
            throw TelevisionStoreError.missingResource("defaults for \(NotificationPreferences.schemaID)")
        }
        let charging: Int64
        switch context.isCharging {
        case .some(true): charging = 1
        case .some(false): charging = 0
        case .none: charging = -1
        }
        return try fetch(.notificationCandidates, [
            "now_us": .integer(unixMicroseconds(now)),
            "tz_offset_seconds": .integer(Int64(timeZone.secondsFromGMT(for: now))),
            "battery_percent": .integer(Int64(context.batteryPercent ?? -1)),
            "is_charging": .integer(charging),
            "default_preferences_json": .text(try text(resource)),
        ]).records.compactMap { row in
            guard let category = row["category"].string, let key = row["candidate_key"].string else { return nil }
            return NotificationCandidate(category: category, candidateKey: key, priority: row["priority"].int64 ?? 0,
                                         subjectID: row["subject_id"].string, variant: row["variant"].string ?? "",
                                         detail: row["detail_int"].int64)
        }
    }

    /// A playlist's playable items in rule order. Pass one large random seed
    /// per sleep session so a shuffle stays fixed for that session.
    public func playlistQueue(playlistID: String, mode: PlaylistRules.Order.Mode, seed: Int64) throws -> [QueueItem] {
        try fetch(.playlistQueue, [
            "playlist_id": .text(playlistID), "mode": .text(mode.rawValue), "seed": .integer(seed),
        ]).records.compactMap { row in
            guard let position = row["position"].int64, let mediaID = row["media_id"].string,
                  let title = row["title"].string else { return nil }
            return QueueItem(position: position, mediaID: mediaID, title: title)
        }
    }

    public func libraryItems() throws -> [LibraryItem] {
        try fetch(.libraryItems).records.compactMap { row in
            guard let mediaID = row["media_id"].string, let path = row["relative_path"].string,
                  let title = row["title"].string, let status = row["probe_status"].string else { return nil }
            return LibraryItem(
                mediaID: mediaID, relativePath: path, title: title, seriesName: row["series_name"].string,
                seasonNumber: row["season_number"].int64, episodeNumber: row["episode_number"].int64,
                durationMilliseconds: row["duration_ms"].int64, probeStatus: status,
                positionMilliseconds: row["position_ms"].int64 ?? 0, starts: row["starts"].int64 ?? 0,
                completions: row["completions"].int64 ?? 0, lastStartMicroseconds: row["last_start_us"].int64,
                hasTranscript: row["has_transcript"].int64 == 1, summary: row["summary"].string
            )
        }
    }

    private func period(_ start: Date, _ end: Date) -> [String: SQLValue] {
        ["start_us": .integer(unixMicroseconds(start)), "end_us": .integer(unixMicroseconds(end))]
    }

    private func single(_ query: NamedQuery, _ parameters: [String: SQLValue]) throws -> SQLRow {
        let rows = try fetch(query, parameters)
        guard !rows.rows.isEmpty else { throw TelevisionStoreError.unexpectedResult("\(query.rawValue) returned no row") }
        return rows.row(0)
    }
}
