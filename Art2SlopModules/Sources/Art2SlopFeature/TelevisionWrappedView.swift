import SwiftData
import SwiftUI

/// Your Wrapped: totals, favourites, streaks and habits from the analytics
/// log. The screen reads only SwiftData, through @Query, so it updates as
/// soon as TelevisionWrappedStore writes a new snapshot.
@MainActor
struct TelevisionWrappedView: View {
    @ObservedObject var store: TelevisionWrappedStore

    var body: some View {
        WrappedScreen(store: store)
            .modelContainer(store.container)
    }
}

@MainActor
private struct WrappedScreen: View {
    @ObservedObject var store: TelevisionWrappedStore
    @Query(sort: \WrappedPeriodRecord.sortIndex) private var periods: [WrappedPeriodRecord]
    @State private var selectedKey: String?

    private var selected: WrappedPeriodRecord? {
        periods.first { $0.key == selectedKey } ?? periods.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let selected {
                    if periods.count > 1 {
                        Picker("Period", selection: Binding(get: { selected.key }, set: { selectedKey = $0 })) {
                            ForEach(periods) { period in
                                Text(period.title).tag(period.key)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("tv.wrapped.period")
                    }
                    WrappedPeriodView(period: selected)
                        .id(selected.key)
                } else if store.isRefreshing {
                    ProgressView("Counting up…")
                        .padding(.top, 48)
                } else {
                    ContentUnavailableView(
                        "Nothing to wrap yet",
                        systemImage: "sparkles",
                        description: Text("Play an episode, a video or some audio, and your year in art2slop appears here.")
                    )
                    .padding(.top, 48)
                }
                if let failure = store.failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("Your Wrapped")
        .task { await store.refresh() }
        .refreshable { await store.refresh() }
    }
}

@MainActor
private struct WrappedPeriodView: View {
    let period: WrappedPeriodRecord
    @Query private var rankings: [WrappedRankingRecord]

    init(period: WrappedPeriodRecord) {
        self.period = period
        let key = period.key
        _rankings = Query(
            filter: #Predicate<WrappedRankingRecord> { $0.periodKey == key },
            sort: [SortDescriptor(\WrappedRankingRecord.rank)]
        )
    }

    private func ranked(_ category: WrappedCategory) -> [WrappedRankingRecord] {
        rankings.filter { $0.category == category.rawValue }
    }

    var body: some View {
        VStack(spacing: 16) {
            headline
            let series = ranked(.series)
            if !series.isEmpty {
                WrappedCard("Top series", systemImage: "tv", tint: .orange) {
                    ForEach(series) { row in
                        WrappedRow(rank: row.rank, title: row.title, value: WrappedFormat.amount(seconds: row.seconds, plays: row.count))
                    }
                }
            }
            let titles = ranked(.title)
            if !titles.isEmpty {
                WrappedCard("Top episodes, videos and audio", systemImage: "play.rectangle.on.rectangle", tint: .pink) {
                    ForEach(titles) { row in
                        WrappedRow(rank: row.rank, title: row.title, subtitle: titleDetail(row),
                                   value: WrappedFormat.amount(seconds: row.seconds, plays: row.count))
                    }
                }
            }
            if period.activeDays > 0 {
                streaks
            }
            if period.lateNights > 0 || period.favouriteHour != nil {
                bedtime
            }
            let binges = ranked(.binge)
            if !binges.isEmpty {
                WrappedCard("Binges", systemImage: "flame", tint: .red) {
                    ForEach(binges) { row in
                        WrappedRow(rank: row.rank, title: row.title,
                                   subtitle: row.date.map { $0.formatted(date: .abbreviated, time: .omitted) },
                                   value: "\(row.count) in a row")
                    }
                }
            }
            let pairs = ranked(.pair)
            if !pairs.isEmpty {
                WrappedCard("Series that follow each other", systemImage: "arrow.triangle.branch", tint: .blue) {
                    ForEach(pairs) { row in
                        WrappedRow(rank: row.rank, title: "\(row.title) → \(row.subtitle ?? "")",
                                   value: row.count == 1 ? "Once" : "\(row.count) times")
                    }
                }
            }
            let searches = ranked(.search)
            if !searches.isEmpty {
                WrappedCard("Searches", systemImage: "magnifyingglass", tint: .teal) {
                    ForEach(searches) { row in
                        WrappedRow(rank: row.rank, title: row.title, value: row.count == 1 ? "Once" : "\(row.count) times")
                    }
                }
            }
            Text("Counted on this device from your activity log. Updated \(period.refreshedAt.formatted(date: .omitted, time: .shortened)).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var headline: some View {
        WrappedCard(period.title, systemImage: "sparkles", tint: .indigo) {
            VStack(alignment: .leading, spacing: 4) {
                if period.totalSeconds > 0 {
                    Text(WrappedFormat.duration(period.totalSeconds))
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text(timeBreakdown)
                        .foregroundStyle(.secondary)
                } else {
                    Text(period.plays == 1 ? "1 play" : "\(period.plays) plays")
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text("Time watched appears here after your next play.")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                WrappedStat(value: period.plays, label: "plays")
                WrappedStat(value: period.finishes, label: "played to the end")
                WrappedStat(value: period.activeDays, label: period.activeDays == 1 ? "day with a play" : "days with a play")
                WrappedStat(value: period.seriesCount, label: "series")
            }
        }
    }

    private var timeBreakdown: String {
        switch (period.watchedSeconds > 0, period.listenedSeconds > 0) {
        case (true, true):
            return "\(WrappedFormat.duration(period.watchedSeconds)) watched · \(WrappedFormat.duration(period.listenedSeconds)) listened"
        case (true, false):
            return "watched"
        default:
            return "listened"
        }
    }

    private var streaks: some View {
        WrappedCard("Streaks", systemImage: "calendar", tint: .green) {
            VStack(alignment: .leading, spacing: 4) {
                Text(WrappedFormat.days(period.longestStreakDays) + " in a row")
                    .font(.title2.bold())
                if let range = WrappedFormat.dateRange(period.longestStreakStart, period.longestStreakEnd) {
                    Text("Your longest streak, \(range)").foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if period.currentStreakDays > 0 {
                Label("\(WrappedFormat.days(period.currentStreakDays)) and counting", systemImage: "bolt.fill")
            }
        }
    }

    private var bedtime: some View {
        WrappedCard("Bedtime", systemImage: "moon.stars", tint: .purple) {
            if period.lateNights > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text(period.lateNights == 1 ? "1 late night" : "\(period.lateNights) late nights")
                        .font(.title2.bold())
                    Text("Nights you pressed play after 9 pm").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let minute = period.usualBedtimeMinute {
                Label("Usually around \(WrappedFormat.clockTime(minute: minute))", systemImage: "bed.double")
            }
            if let hour = period.favouriteHour {
                Label("Most plays start at \(WrappedFormat.clockTime(minute: hour * 60))", systemImage: "clock")
            }
        }
    }

    private func titleDetail(_ row: WrappedRankingRecord) -> String? {
        let kind = row.kind == "audio" ? "Audio" : (row.kind == "video" ? "Video" : nil)
        switch (row.subtitle, kind) {
        case let (code?, kind?): return "\(code) · \(kind)"
        case let (code?, nil): return code
        case let (nil, kind?): return kind
        default: return nil
        }
    }
}

@MainActor
private struct WrappedCard<Content: View>: View {
    private let title: String
    private let systemImage: String
    private let tint: Color
    private let content: Content

    init(_ title: String, systemImage: String, tint: Color, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(tint)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

@MainActor
private struct WrappedRow: View {
    let rank: Int
    let title: String
    var subtitle: String?
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(rank)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 20, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private struct WrappedStat: View {
    let value: Int
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.formatted())
                .font(.title3.bold().monospacedDigit())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Wording and formats for Wrapped values, in the device's locale.
enum WrappedFormat {
    static func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        )
    }

    /// Measured time when there is some, otherwise the number of plays.
    static func amount(seconds: Double, plays: Int) -> String {
        if seconds > 0 { return duration(seconds) }
        return plays == 1 ? "1 play" : "\(plays) plays"
    }

    static func days(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }

    /// `minute` after local midnight, as a clock time such as 10:45 PM.
    static func clockTime(minute: Int, calendar: Calendar = .current) -> String {
        let time = calendar.date(bySettingHour: minute / 60 % 24, minute: minute % 60, second: 0, of: Date()) ?? Date()
        return time.formatted(date: .omitted, time: .shortened)
    }

    /// Two local yyyy-MM-dd dates as a short range, such as Mar 10 – 12.
    static func dateRange(_ first: String?, _ last: String?, calendar: Calendar = .current) -> String? {
        guard let first = first.flatMap({ localDate($0, calendar: calendar) }),
              let last = last.flatMap({ localDate($0, calendar: calendar) }) else { return nil }
        if first == last { return first.formatted(.dateTime.month(.abbreviated).day()) }
        return (first..<last).formatted(.interval.month(.abbreviated).day())
    }

    static func localDate(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
