import Foundation

/// A Wrapped period: one local calendar year, or all time.
public struct TelevisionWrappedPeriod: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case year(Int)
        case allTime
    }

    public let kind: Kind
    /// Inclusive start; nil for all time.
    public let start: Date?
    /// Exclusive end; nil for all time.
    public let end: Date?

    public init(kind: Kind, start: Date?, end: Date?) {
        self.kind = kind
        self.start = start
        self.end = end
    }

    public var id: String { key }

    public var key: String {
        switch kind {
        case let .year(year): return String(year)
        case .allTime: return "all"
        }
    }

    public var title: String {
        switch kind {
        case let .year(year): return String(year)
        case .allTime: return "All time"
        }
    }

    /// The calendar year `year`, from local midnight on 1 January in `calendar`'s time zone.
    public static func year(_ year: Int, calendar: Calendar) -> TelevisionWrappedPeriod? {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return nil }
        return TelevisionWrappedPeriod(kind: .year(year), start: start, end: end)
    }

    public static let allTime = TelevisionWrappedPeriod(kind: .allTime, start: nil, end: nil)
}

/// Everything the Wrapped screen shows for one period, as the SQL computed it.
public struct TelevisionWrappedReport: Sendable, Equatable {
    public struct Series: Sendable, Equatable {
        public let seriesName: String
        public let plays: Int
        public let finishes: Int
        public let seconds: Double
    }

    public struct Title: Sendable, Equatable {
        public enum ItemType: String, Sendable, Equatable { case episode, file }
        public let title: String
        public let itemType: ItemType
        /// Episodes only.
        public let seriesName: String?
        public let season: Int?
        public let episode: Int?
        /// "video" or "audio"; unknown for an episode with no measured time.
        public let mediaKind: String?
        public let plays: Int
        public let finishes: Int
        public let seconds: Double
    }

    public struct Binge: Sendable, Equatable {
        public let seriesName: String
        public let episodes: Int
        public let startedAt: Date
        public let lastStartedAt: Date
    }

    public struct Search: Sendable, Equatable {
        public let term: String
        public let uses: Int
        public let lastUsedAt: Date
    }

    public struct SeriesPair: Sendable, Equatable {
        public let fromSeries: String
        public let toSeries: String
        public let transitions: Int
    }

    public let period: TelevisionWrappedPeriod
    /// The order periods are listed in: years from newest, then all time.
    public let sortIndex: Int

    public let plays: Int
    public let episodePlays: Int
    public let filePlays: Int
    public let finishes: Int
    public let watchedSeconds: Double
    public let listenedSeconds: Double
    public let seriesCount: Int
    public let searchCount: Int
    public let firstPlayedAt: Date?
    public let lastPlayedAt: Date?

    public let activeDays: Int
    public let longestStreakDays: Int
    /// Local dates, yyyy-MM-dd.
    public let longestStreakStart: String?
    public let longestStreakEnd: String?
    public let currentStreakDays: Int

    public let lateNights: Int
    public let latePlays: Int
    /// Minutes after local midnight.
    public let usualBedtimeMinute: Int?
    /// 0...23, local.
    public let favouriteHour: Int?
    public let favouriteHourPlays: Int

    public let topSeries: [Series]
    public let topTitles: [Title]
    public let binges: [Binge]
    public let searches: [Search]
    public let seriesPairs: [SeriesPair]

    /// Nothing was played or searched in the period.
    public var isEmpty: Bool { plays == 0 && searchCount == 0 && watchedSeconds == 0 && listenedSeconds == 0 }
}
