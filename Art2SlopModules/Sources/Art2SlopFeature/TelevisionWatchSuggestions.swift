import Foundation
import LocalAnalytics
import os
import SwiftUI
import Art2SlopCore
import Art2SlopWrapped
import Art2SlopModel

/// Something on the home screen to watch or listen to now, and why: what to
/// resume, the next episode of a series, what is played after what was
/// played lately, what is usually played at this time of day or often, and
/// what has never been played.
struct TelevisionWatchSuggestion: Identifiable {
    typealias Reason = TrackingEvent.SuggestionReason

    let reason: Reason
    let media: PlaybackMedia
    /// For after and topics: the series or file played lately that this
    /// follows or shares topics with, and whether that is audio.
    var because: String? = nil
    var becauseIsAudio = false
    /// For topics: the words the two share, the heaviest first.
    var words: [String] = []
    /// For after: of the times `because` was played, the share that this
    /// followed.
    var confidence: Double = 0

    var id: URL { media.id }

    /// The series, or the file's title.
    var title: String {
        switch media {
        case let .episode(episode): return episode.seriesName
        case let .file(file): return file.title
        }
    }

    /// The episode's numbers and title, or the file's kind.
    var detail: String {
        switch media {
        case let .episode(episode):
            guard let title = episode.title, !title.isEmpty else { return episode.titleShort }
            return "\(episode.titleShort) · \(title)"
        case let .file(file): return file.isAudio ? "Audio" : "Video"
        }
    }

    /// Why it is suggested, as the row says it.
    var label: String {
        switch reason {
        case .resume:
            guard let left = Self.minutesLeft(in: media) else { return "Continue" }
            return "Continue · \(left) min left"
        case .next: return "Next episode"
        case .after:
            guard let because else { return "Played after what you played" }
            return confidence >= 0.5 ? "Often played after \(because)" : "Sometimes played after \(because)"
        case .topics:
            guard let because, words.count >= 2 else { return "Shares topics with what you played" }
            return "Shares \(words[0]) and \(words[1]) with \(because)"
        case .usual: return "Usually around now"
        case .often: return "You play this often"
        case .new: return "New"
        }
    }

    static func minutesLeft(in media: PlaybackMedia) -> Int? {
        guard let duration = media.probe.duration, let position = Self.position(of: media),
              duration.isFinite, duration > position else { return nil }
        return max(1, Int(((duration - position) / 60).rounded(.up)))
    }

    static func position(of media: PlaybackMedia) -> TimeInterval? {
        switch media {
        case let .episode(episode): return episode.timeWatched
        case let .file(file): return file.timeWatched
        }
    }
}

/// Puts the log's signals together with the library as it is now. The log
/// says what was started, finished, played after what, and how often and
/// when; the library says what is still there, where each item was left, and
/// what was never played.
enum TelevisionWatchSuggestionBuilder {
    /// Less than this into an item, or less than this left, is nothing to resume.
    static let resumeMargin: TimeInterval = 30
    /// A file counts as new for this long after the library first found it.
    static let newFileAge: TimeInterval = 30 * 86_400

    /// At most `perReason` suggestions of each reason and `limit` in all:
    /// resume first, then next, after, topics, usual, often and new. Each
    /// item is suggested once, for its first reason. Past resume and next,
    /// no series or file is suggested twice, and topics never suggest what
    /// was played lately. What can't be played is never suggested.
    static func suggestions(
        signals: [TelevisionWatchSignal],
        affinities: [TelevisionAffinitySignal] = [],
        topics: [TopicNeighbor] = [],
        frecency: [TelevisionFrecencySignal] = [],
        played: TelevisionPlayedItems,
        episodes: [TelevisionEpisode],
        files: [TelevisionMediaFile],
        now: Date,
        perReason: Int = 2,
        limit: Int = 8
    ) -> [TelevisionWatchSuggestion] {
        let library = Library(episodes: episodes, files: files)
        var result: [TelevisionWatchSuggestion] = []
        var seen = Set<URL>()
        var counts: [TelevisionWatchSuggestion.Reason: Int] = [:]
        func add(_ media: PlaybackMedia?, _ reason: TelevisionWatchSuggestion.Reason,
                 because: String? = nil, becauseIsAudio: Bool = false, words: [String] = [],
                 confidence: Double = 0) {
            guard let media, media.probe.status != .unsupported, result.count < limit,
                  counts[reason, default: 0] < perReason, seen.insert(media.id).inserted else { return }
            counts[reason, default: 0] += 1
            result.append(TelevisionWatchSuggestion(reason: reason, media: media, because: because,
                                                    becauseIsAudio: becauseIsAudio, words: words,
                                                    confidence: confidence))
        }
        /// Whether a series or file, by logged name, is suggested already, or
        /// is among `excluded`.
        func isTaken(_ key: Library.Key, excluded: Set<Library.Key> = []) -> Bool {
            excluded.contains(key) || result.contains { Library.key(of: $0.media) == key }
        }

        for signal in signals where signal.reason == .resume {
            guard let media = library.media(for: signal), canResume(media) else { continue }
            add(media, .resume)
        }
        for signal in signals where signal.reason == .next {
            guard let name = signal.seriesName, let season = signal.season, let episode = signal.episode else { continue }
            add(library.episode(after: season, episode, in: name).map(PlaybackMedia.episode), .next)
        }
        // What is played after the items played lately, and for those that
        // nothing follows often enough yet, what shares their transcripts'
        // topics. An item played lately can follow another; topics only
        // suggest what was not.
        let lately = Set(affinities.compactMap { signal -> Library.Key? in
            switch signal.kind {
            case .thin: return Library.Key(signal.itemType, signal.itemName)
            case .after: return signal.becauseType.flatMap { type in signal.becauseName.map { Library.Key(type, $0) } }
            }
        })
        for signal in affinities where signal.kind == .after {
            let key = Library.Key(signal.itemType, signal.itemName)
            guard !isTaken(key) else { continue }
            let because = signal.becauseName.map { name in
                library.displayName(of: Library.Key(signal.becauseType ?? .series, name)) ?? name
            }
            add(library.entry(for: key, season: signal.season, episode: signal.episode, finished: signal.finished),
                .after, because: because, becauseIsAudio: signal.becauseKind == "audio",
                confidence: signal.confidence)
        }
        for neighbor in topics {
            let key = Library.Key(neighbor.item)
            guard !isTaken(key, excluded: lately) else { continue }
            add(library.entry(for: key, season: nil, episode: nil, finished: nil), .topics,
                because: neighbor.anchor.name, becauseIsAudio: library.isAudio(Library.Key(neighbor.anchor)),
                words: neighbor.words)
        }
        // Frecency: what is played around this time of day, then what is
        // played often at other times; either on two days or more.
        for usualNow in [true, false] {
            for signal in frecency where signal.isUsualNow == usualNow && signal.days >= 2 {
                let key = Library.Key(signal.itemType, signal.itemName)
                guard !isTaken(key) else { continue }
                add(library.entry(for: key, season: signal.season, episode: signal.episode, finished: signal.finished),
                    usualNow ? .usual : .often)
            }
        }
        let newFiles = files
            .filter { file in
                !played.fileTitles.contains(Library.logged(file.title))
                    && file.addedAt.map { now.timeIntervalSince($0) <= newFileAge } ?? false
            }
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        for file in newFiles { add(.file(file), .new) }
        for name in library.seriesNames where !played.seriesNames.contains(name) {
            add(library.episodes(in: name).first.map(PlaybackMedia.episode), .new)
        }
        return result
    }

    /// The items played lately that nothing follows often enough yet, by
    /// their names in the library, for the transcript topics to fill in.
    static func topicAnchors(for affinities: [TelevisionAffinitySignal], episodes: [TelevisionEpisode],
                             files: [TelevisionMediaFile]) -> [TopicItem] {
        let library = Library(episodes: episodes, files: files)
        return affinities.filter { $0.kind == .thin }.compactMap { signal in
            let key = Library.Key(signal.itemType, signal.itemName)
            return library.displayName(of: key).map { TopicItem(kind: key.isSeries ? .series : .file, name: $0) }
        }
    }

    /// Whether there is a saved position worth going back to.
    static func canResume(_ media: PlaybackMedia) -> Bool {
        guard let position = TelevisionWatchSuggestion.position(of: media), position >= resumeMargin else { return false }
        guard let duration = media.probe.duration, duration.isFinite else { return true }
        return duration - position >= resumeMargin
    }

    /// The library by the names the log records: a series or file title
    /// limited to 100 characters, as AppManager logs them.
    struct Library {
        /// A series or a file, by its logged name.
        struct Key: Hashable {
            let isSeries: Bool
            let name: String

            init(series: Bool, _ name: String) {
                isSeries = series
                self.name = Library.logged(name)
            }

            init(_ type: TelevisionLoggedItemType, _ name: String) {
                self.init(series: type == .series, name)
            }

            init(_ item: TopicItem) {
                self.init(series: item.kind == .series, item.name)
            }
        }

        static func key(of media: PlaybackMedia) -> Key {
            switch media {
            case let .episode(episode): return Key(series: true, episode.seriesName)
            case let .file(file): return Key(series: false, file.title)
            }
        }

        private var bySeries: [String: [TelevisionEpisode]] = [:]
        private var byTitle: [String: TelevisionMediaFile] = [:]
        /// Every series, in name order.
        let seriesNames: [String]

        init(episodes: [TelevisionEpisode], files: [TelevisionMediaFile]) {
            var grouped: [String: [TelevisionEpisode]] = [:]
            for episode in episodes { grouped[Self.logged(episode.seriesName), default: []].append(episode) }
            bySeries = grouped.mapValues { values in
                values.sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
            }
            for file in files.sorted(by: { $0.filename < $1.filename }) where byTitle[Self.logged(file.title)] == nil {
                byTitle[Self.logged(file.title)] = file
            }
            seriesNames = bySeries.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        static func logged(_ name: String) -> String { String(name.prefix(TrackingEvent.stringLimit)) }

        func episodes(in series: String) -> [TelevisionEpisode] { bySeries[series] ?? [] }

        func episode(_ series: String, _ season: Int, _ episode: Int) -> TelevisionEpisode? {
            episodes(in: series).first { $0.seasonNumber == season && $0.episodeNumber == episode }
        }

        /// The first episode in season and episode order after the one named.
        func episode(after season: Int, _ episode: Int, in series: String) -> TelevisionEpisode? {
            episodes(in: series).first { ($0.seasonNumber, $0.episodeNumber) > (season, episode) }
        }

        /// The series' name or the file's title as the library has it, which
        /// can be longer than the log's.
        func displayName(of key: Key) -> String? {
            key.isSeries ? episodes(in: key.name).first?.seriesName : byTitle[key.name]?.title
        }

        func isAudio(_ key: Key) -> Bool {
            !key.isSeries && byTitle[key.name]?.isAudio == true
        }

        /// Where to start a series or file suggested for what it follows, its
        /// topics or its frecency: a file from where it was left; a series at
        /// the episode after its latest one started (`season` and `episode`)
        /// if that was finished, at that one if not, or else at an episode
        /// left partway, or its first.
        func entry(for key: Key, season: Int?, episode number: Int?, finished: Bool?) -> PlaybackMedia? {
            guard key.isSeries else { return byTitle[key.name].map(PlaybackMedia.file) }
            let all = episodes(in: key.name)
            if let season, let number, let current = episode(key.name, season, number) {
                if finished == true {
                    return episode(after: current.seasonNumber, current.episodeNumber, in: key.name).map(PlaybackMedia.episode)
                }
                return .episode(current)
            }
            let partway = all.first { TelevisionWatchSuggestionBuilder.canResume(.episode($0)) }
            return (partway ?? all.first).map(PlaybackMedia.episode)
        }

        func media(for signal: TelevisionWatchSignal) -> PlaybackMedia? {
            if let title = signal.mediaTitle { return byTitle[title].map(PlaybackMedia.file) }
            guard let name = signal.seriesName, let season = signal.season, let number = signal.episode else { return nil }
            return episode(name, season, number).map(PlaybackMedia.episode)
        }
    }
}

/// The home screen's suggestions, read from the analytics log each time the
/// library or the log changes, with transcript topics from the content store
/// where the log has too little. Without a log there are none.
@MainActor
final class TelevisionWatchSuggestionsModel: ObservableObject {
    @Published private(set) var suggestions: [TelevisionWatchSuggestion] = []

    private let queries: TelevisionWrappedQueries?
    private let topics: (any TelevisionTopicNeighbors)?
    private let now: () -> Date
    private let calendar: () -> Calendar
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Suggestions")

    /// Without `topics`, nothing fills in for thin play history.
    init(queries: TelevisionWrappedQueries? = nil, topics: (any TelevisionTopicNeighbors)? = nil,
         now: @escaping () -> Date = { Date() }, calendar: @escaping () -> Calendar = { Calendar.current }) {
        self.queries = queries ?? (try? TelevisionWrappedQueries())
        self.topics = topics
        self.now = now
        self.calendar = calendar
    }

    func refresh(analytics: LocalAnalytics?, episodes: [TelevisionEpisode], files: [TelevisionMediaFile]) async {
        guard let analytics, let queries else {
            suggestions = []
            return
        }
        let date = now()
        let calendar = self.calendar()
        do {
            let signals = try await queries.watchSignals(from: analytics, now: date, calendar: calendar)
            let affinities = try await queries.affinitySignals(from: analytics, now: date, calendar: calendar)
            let frecency = try await queries.frecencySignals(from: analytics, now: date, calendar: calendar)
            let played = try await queries.playedItems(from: analytics, now: date, calendar: calendar)
            let anchors = TelevisionWatchSuggestionBuilder.topicAnchors(for: affinities, episodes: episodes, files: files)
            // Topics only fill in: without the content store there are none.
            var neighbors: [TopicNeighbor] = []
            if let topics, !anchors.isEmpty {
                neighbors = (try? await topics.topicNeighbors(of: anchors, limit: 2)) ?? []
            }
            try Task.checkCancellation()
            suggestions = TelevisionWatchSuggestionBuilder.suggestions(
                signals: signals, affinities: affinities, topics: neighbors, frecency: frecency, played: played,
                episodes: episodes, files: files, now: date
            )
        } catch is CancellationError {
            return
        } catch {
            logger.error("Watch suggestions could not be read: \(String(describing: error), privacy: .private)")
            suggestions = []
        }
    }
}

/// The home screen's Up Next section. Choosing a suggestion plays it as the
/// library would: from where it was left, or from the start.
struct TelevisionWatchSuggestionsSection: View {
    @ObservedObject var appManager: AppManager
    let suggestions: [TelevisionWatchSuggestion]

    var body: some View {
        if !suggestions.isEmpty {
            Section("Up Next") {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { position, suggestion in
                    Button {
                        appManager.recordSuggestionChoice(suggestion, position: position)
                        switch suggestion.media {
                        case let .episode(episode): appManager.startPlayback(episode)
                        case let .file(file): appManager.startPlayback(file)
                        }
                    } label: {
                        row(suggestion)
                    }
                    .accessibilityIdentifier("tv.home.suggestion.\(suggestion.reason.rawValue)")
                }
            }
        }
    }

    private func row(_ suggestion: TelevisionWatchSuggestion) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(for: suggestion.reason))
                .frame(width: 28)
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.title).bold().lineLimit(2).multilineTextAlignment(.leading)
                Text(suggestion.detail).font(.subheadline).lineLimit(1)
                Text(suggestion.label).font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func icon(for reason: TelevisionWatchSuggestion.Reason) -> String {
        switch reason {
        case .resume: return "play.circle"
        case .next: return "forward.end"
        case .after: return "arrow.turn.down.right"
        case .topics: return "text.bubble"
        case .usual: return "clock"
        case .often: return "star"
        case .new: return "sparkles"
        }
    }
}
