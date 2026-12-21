import Foundation
import LocalAnalytics
import Art2SlopCore
import Art2SlopWrapped
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

/// The home screen's suggestions: the log's signals put together with the
/// library, and the model reading a real in-memory log.
final class TelevisionWatchSuggestionsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let documents = URL(fileURLWithPath: "/watch-fixtures", isDirectory: true)

    func episode(_ series: String, _ season: Int, _ number: Int, watched: TimeInterval? = nil,
                 duration: TimeInterval? = 1_320, title: String? = nil) -> TelevisionEpisode {
        var episode = TelevisionEpisode(
            seriesName: series, seasonNumber: season, episodeNumber: number,
            localUrl: Self.documents.appendingPathComponent("\(series) - S\(season)E\(number).mp4"),
            timeWatched: watched
        )
        episode.probe = TelevisionMediaProbe(status: .playable, duration: duration)
        episode.title = title
        return episode
    }

    func file(_ name: String, watched: TimeInterval? = nil, duration: TimeInterval? = 3_600,
              addedDaysAgo: Double? = 40, status: TelevisionProbeStatus = .playable) throws -> TelevisionMediaFile {
        var file = try XCTUnwrap(TelevisionMediaFile(at: Self.documents.appendingPathComponent(name)))
        file.timeWatched = watched
        file.probe = TelevisionMediaProbe(status: status, duration: duration)
        file.addedAt = addedDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
        return file
    }

    func signal(_ reason: TelevisionWatchSignal.Reason, series: String? = nil, _ season: Int? = nil, _ number: Int? = nil,
                title: String? = nil, finished: Bool? = nil) -> TelevisionWatchSignal {
        TelevisionWatchSignal(reason: reason, seriesName: series, season: season, episode: number, mediaTitle: title,
                              lastAt: now.addingTimeInterval(-3_600), finished: finished)
    }

    func after(_ name: String, series: Bool = true, because: String, becauseSeries: Bool = true,
               audio: Bool = false, confidence: Double = 0.5, season: Int? = nil, episode: Int? = nil,
               finished: Bool? = nil) -> TelevisionAffinitySignal {
        TelevisionAffinitySignal(kind: .after, itemType: series ? .series : .file, itemName: name, score: confidence,
                                 becauseType: becauseSeries ? .series : .file, becauseName: because,
                                 becauseKind: audio ? "audio" : nil, support: 2, confidence: confidence, lift: 2,
                                 season: season, episode: episode, finished: finished, lastAt: now)
    }

    func thin(_ name: String, series: Bool = true) -> TelevisionAffinitySignal {
        TelevisionAffinitySignal(kind: .thin, itemType: series ? .series : .file, itemName: name, lastAt: now)
    }

    func frecent(_ name: String, series: Bool = true, nearby: Double = 1, days: Int = 2, season: Int? = nil,
                 episode: Int? = nil, finished: Bool? = nil) -> TelevisionFrecencySignal {
        TelevisionFrecencySignal(itemType: series ? .series : .file, itemName: name, score: 100, nearby: nearby,
                                 starts: days, days: days, lastAt: now, season: season, episode: episode, finished: finished)
    }

    func summary(_ suggestions: [TelevisionWatchSuggestion]) -> [String] {
        suggestions.map { "\($0.reason.rawValue): \($0.title) \($0.detail)" }
    }

    func testEachReasonFindsItsItemInTheLibraryAsItIsNow() throws {
        let office = [episode("The Office", 1, 2), episode("The Office", 1, 3, watched: 600),
                      episode("The Office", 2, 1)]
        let parks = [episode("Parks", 2, 5), episode("Parks", 3, 1)]
        let rain = try file("Rain Sounds.m4a", watched: 1_200)
        let signals = [
            signal(.resume, series: "The Office", 1, 3),
            signal(.resume, title: "Rain Sounds"),
            signal(.next, series: "Parks", 2, 5),
            signal(.next, series: "The Office", 1, 3),
        ]

        let suggestions = TelevisionWatchSuggestionBuilder.suggestions(
            signals: signals, frecency: [frecent("Rain Sounds", series: false)],
            played: TelevisionPlayedItems(seriesNames: ["The Office", "Parks"], fileTitles: ["Rain Sounds"]),
            episodes: office + parks, files: [rain], now: now
        )

        XCTAssertEqual(summary(suggestions), [
            "resume: The Office S1:E3",
            "resume: Rain Sounds Audio",
            "next: Parks S3:E1",
            "next: The Office S2:E1",
        ], "A season's last episode is followed by the next season's first; Rain Sounds is suggested once")
        XCTAssertEqual(suggestions[0].label, "Continue · 12 min left")
        XCTAssertEqual(suggestions[2].label, "Next episode")
    }

    func testOnlyAPositionWorthGoingBackToIsResumed() throws {
        let barely = episode("Show", 1, 1, watched: 10)
        let almostDone = episode("Show", 1, 2, watched: 1_300)
        let unknownLength = episode("Show", 1, 3, watched: 90, duration: nil)
        let broken = try file("Broken.mov", watched: 100, status: .unsupported)

        let suggestions = TelevisionWatchSuggestionBuilder.suggestions(
            signals: [signal(.resume, series: "Show", 1, 1), signal(.resume, series: "Show", 1, 2),
                      signal(.resume, series: "Show", 1, 3), signal(.resume, title: "Broken")],
            played: TelevisionPlayedItems(seriesNames: ["Show"], fileTitles: ["Broken"]),
            episodes: [barely, almostDone, unknownLength], files: [broken], now: now
        )

        XCTAssertEqual(summary(suggestions), ["resume: Show S1:E3"])
        XCTAssertEqual(suggestions.first?.label, "Continue")
    }

    func testAFrecentSeriesGoesOnFromItsLatestEpisode() {
        let show = [episode("Show", 1, 1), episode("Show", 1, 2), episode("Show", 1, 3)]
        func suggest(_ signal: TelevisionFrecencySignal) -> [String] {
            summary(TelevisionWatchSuggestionBuilder.suggestions(
                signals: [], frecency: [signal],
                played: TelevisionPlayedItems(seriesNames: ["Show"]), episodes: show, files: [], now: now
            ))
        }

        XCTAssertEqual(suggest(frecent("Show", season: 1, episode: 2, finished: true)), ["usual: Show S1:E3"])
        XCTAssertEqual(suggest(frecent("Show", season: 1, episode: 2, finished: false)), ["usual: Show S1:E2"])
        XCTAssertEqual(suggest(frecent("Show", season: 1, episode: 3, finished: true)), [], "Nothing follows the last episode")
        XCTAssertEqual(suggest(frecent("Show", season: 1, episode: 9, finished: false)), ["usual: Show S1:E1"],
                       "An episode no longer there: the first")
        XCTAssertEqual(suggest(frecent("Show", nearby: 0.4, season: 1, episode: 1, finished: false)),
                       ["often: Show S1:E1"], "Mostly at other times of day")
        XCTAssertEqual(suggest(frecent("Show", days: 1, season: 1, episode: 1, finished: false)), [],
                       "One day is not a habit")
    }

    func testAroundNowComesBeforeOftenAndEachSeriesOnce() throws {
        let show = [episode("Show", 1, 1), episode("Show", 1, 2)]
        let rain = try file("Rain Sounds.m4a")

        let suggestions = TelevisionWatchSuggestionBuilder.suggestions(
            signals: [signal(.next, series: "Show", 1, 1)],
            frecency: [frecent("Show", nearby: 0.2, season: 1, episode: 1, finished: true),
                       frecent("Rain Sounds", series: false, nearby: 0.9)],
            played: TelevisionPlayedItems(seriesNames: ["Show"], fileTitles: ["Rain Sounds"]),
            episodes: show, files: [rain], now: now
        )

        XCTAssertEqual(summary(suggestions), ["next: Show S1:E2", "usual: Rain Sounds Audio"],
                       "Show is suggested already as the next episode")
        XCTAssertEqual(suggestions.map(\.label), ["Next episode", "Usually around now"])
    }

    func testNewIsWhatWasNeverPlayed() throws {
        let files = [try file("Old.mov", addedDaysAgo: 45), try file("Clip.mov", addedDaysAgo: 2),
                     try file("Newer.mov", addedDaysAgo: 1), try file("Seen.mov", addedDaysAgo: 1)]
        let episodes = [episode("Unseen Show", 1, 2), episode("Unseen Show", 1, 1), episode("Watched Show", 1, 1)]

        let suggestions = TelevisionWatchSuggestionBuilder.suggestions(
            signals: [], played: TelevisionPlayedItems(seriesNames: ["Watched Show"], fileTitles: ["Seen"]),
            episodes: episodes, files: files, now: now, perReason: 3
        )

        XCTAssertEqual(summary(suggestions), ["new: Newer Video", "new: Clip Video", "new: Unseen Show S1:E1"],
                       "Files added in the last 30 days, the newest first, then a series' first episode")
    }

    func testLimitsAndLongNames() {
        let long = String(repeating: "Long Series Name ", count: 8)
        let show = (1...6).map { episode(long, 1, $0, watched: 100) }

        let suggestions = TelevisionWatchSuggestionBuilder.suggestions(
            signals: (1...6).map { signal(.resume, series: String(long.prefix(100)), 1, $0) },
            played: TelevisionPlayedItems(seriesNames: [String(long.prefix(100))]),
            episodes: show, files: [], now: now
        )

        XCTAssertEqual(suggestions.map(\.media.id), [show[0].id, show[1].id], "Two of each, matched by the logged name")
    }

    func testWhatIsPlayedAfterStartsWhereItsSeriesWasLeftAndSaysHowOften() throws {
        let parks = [episode("Parks", 1, 3), episode("Parks", 1, 4), episode("Parks", 2, 1)]
        let office = [episode("The Office", 1, 1)]
        let files = [try file("Rain Sounds.m4a"), try file("Ocean Waves.m4a", watched: 600)]
        let played = TelevisionPlayedItems(seriesNames: ["Parks", "The Office"], fileTitles: ["Rain Sounds", "Ocean Waves"])
        func suggest(_ signals: [TelevisionAffinitySignal]) -> [TelevisionWatchSuggestion] {
            TelevisionWatchSuggestionBuilder.suggestions(signals: [], affinities: signals, played: played,
                                                         episodes: office + parks, files: files, now: now)
        }

        let suggestions = suggest([
            after("Parks", because: "The Office", confidence: 2.0 / 3, season: 1, episode: 3, finished: true),
            after("Ocean Waves", series: false, because: "Rain Sounds", becauseSeries: false, audio: true, confidence: 0.3),
        ])

        XCTAssertEqual(summary(suggestions), ["after: Parks S1:E4", "after: Ocean Waves Audio"])
        XCTAssertEqual(suggestions.map(\.label), ["Often played after The Office", "Sometimes played after Rain Sounds"])
        XCTAssertEqual(summary(suggest([after("Parks", because: "The Office", season: 1, episode: 3, finished: false)])),
                       ["after: Parks S1:E3"], "Left unfinished: that episode")
        XCTAssertEqual(summary(suggest([after("Parks", because: "The Office", season: 9, episode: 1, finished: true)])),
                       ["after: Parks S1:E3"], "An episode no longer there: the first")
        XCTAssertEqual(summary(suggest([after("Parks", because: "The Office", season: 2, episode: 1, finished: true)])),
                       [], "Nothing after the last episode")
    }

    func testTopicsFillInForWhatNothingGoesWithYet() throws {
        let office = [episode("The Office", 1, 1), episode("The Office", 1, 2)]
        let rock = [episode("30 Rock", 1, 1)]
        let studio = try file("Studio Sixty.mov")
        func neighbor(_ item: TopicItem, _ words: [String]) -> TopicNeighbor {
            TopicNeighbor(anchor: TopicItem(kind: .series, name: "30 Rock"), item: item, shared: words.count,
                          similarity: 0.3, words: words)
        }

        let suggestions = TelevisionWatchSuggestionBuilder.suggestions(
            signals: [signal(.next, series: "The Office", 1, 1)], affinities: [thin("30 Rock")],
            topics: [neighbor(TopicItem(kind: .file, name: "Studio Sixty"), ["studio", "sketch"]),
                     neighbor(TopicItem(kind: .series, name: "The Office"), ["nbc", "office"])],
            played: TelevisionPlayedItems(seriesNames: ["The Office", "30 Rock"], fileTitles: ["Studio Sixty"]),
            episodes: office + rock, files: [studio], now: now
        )

        XCTAssertEqual(summary(suggestions), ["next: The Office S1:E2", "topics: Studio Sixty Video"],
                       "The Office is suggested already, so not again for its topics")
        XCTAssertEqual(suggestions[1].label, "Shares studio and sketch with 30 Rock")
    }

    func testThinItemsAreLookedUpByTheirNamesInTheLibrary() {
        let long = String(repeating: "Long Series Name ", count: 8)
        let anchors = TelevisionWatchSuggestionBuilder.topicAnchors(
            for: [thin("30 Rock"), thin(String(long.prefix(100))), thin("Gone", series: false),
                  after("Parks", because: "30 Rock")],
            episodes: [episode("30 Rock", 1, 1), episode(long, 1, 1)], files: []
        )

        XCTAssertEqual(anchors, [TopicItem(kind: .series, name: "30 Rock"), TopicItem(kind: .series, name: long)])
    }

    @MainActor
    func testTheModelPutsAffinitiesTopicsAndFrecencyTogether() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let office = (1...3).map { episode("The Office", 1, $0) }
        let rock = [episode("30 Rock", 1, 1)]
        let rain = try file("Rain Sounds.m4a")
        func play(_ media: PlaybackMedia, startingHoursAgo hours: Double, for seconds: Int, finished: Bool) async throws {
            let start = now.addingTimeInterval(-hours * 3_600)
            let end = start.addingTimeInterval(TimeInterval(seconds))
            try await analytics.logTelevisionEvent(media.startEvent(origin: .manual), at: start, timeZone: utc)
            try await analytics.logTelevisionEvent(media.playTimeEvent(seconds: Double(seconds)), at: end, timeZone: utc)
            if finished {
                try await analytics.logTelevisionEvent(media.finishEvent, at: end, timeZone: utc)
            }
        }
        // Two evenings of The Office then Rain Sounds, six hours from this
        // time of day; lately The Office alone, and 30 Rock, which nothing
        // goes with yet.
        try await play(.episode(office[0]), startingHoursAgo: 20 * 24 + 6, for: 1_320, finished: true)
        try await play(.file(rain), startingHoursAgo: 20 * 24 + 6 - 23.0 / 60, for: 900, finished: false)
        try await play(.episode(office[1]), startingHoursAgo: 18 * 24 + 6, for: 1_320, finished: true)
        try await play(.file(rain), startingHoursAgo: 18 * 24 + 6 - 23.0 / 60, for: 900, finished: false)
        try await play(.episode(office[2]), startingHoursAgo: 2 * 24 + 6, for: 1_320, finished: true)
        try await play(.episode(rock[0]), startingHoursAgo: 24 + 6, for: 1_260, finished: true)
        let topics = StubTopics([TopicNeighbor(
            anchor: TopicItem(kind: .series, name: "30 Rock"), item: TopicItem(kind: .file, name: "Studio Sixty"),
            shared: 2, similarity: 0.3, words: ["studio", "sketch"]
        )])
        let model = TelevisionWatchSuggestionsModel(queries: try TelevisionWrappedQueries(), topics: topics,
                                                    now: { self.now }, calendar: { calendar })

        await model.refresh(analytics: analytics, episodes: office + rock, files: [rain, try file("Studio Sixty.mov")])

        XCTAssertEqual(summary(model.suggestions), ["after: Rain Sounds Audio", "topics: Studio Sixty Video"],
                       "Rain Sounds is high in frecency too, but suggested once; The Office has nothing left to play")
        XCTAssertEqual(model.suggestions.map(\.label),
                       ["Often played after The Office", "Shares studio and sketch with 30 Rock"])
        XCTAssertEqual(topics.requests, [[TopicItem(kind: .series, name: "30 Rock")]])
    }

    @MainActor
    func testTheModelReadsTheLog() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let office = [episode("The Office", 1, 1), episode("The Office", 1, 2)]
        func log(_ event: TrackingEvent, hoursAgo: Double) async throws {
            try await analytics.logTelevisionEvent(event, at: now.addingTimeInterval(-hoursAgo * 3_600), timeZone: utc)
        }
        let first = PlaybackMedia.episode(office[0])
        try await log(first.startEvent(origin: .manual), hoursAgo: 48)
        try await log(first.finishEvent, hoursAgo: 47.5)
        let model = TelevisionWatchSuggestionsModel(queries: try TelevisionWrappedQueries(), now: { self.now },
                                                    calendar: { calendar })

        await model.refresh(analytics: analytics, episodes: office, files: [try file("Clip.mov", addedDaysAgo: 3)])

        XCTAssertEqual(summary(model.suggestions), ["next: The Office S1:E2", "new: Clip Video"])
        await model.refresh(analytics: nil, episodes: office, files: [])
        XCTAssertTrue(model.suggestions.isEmpty, "Without the log there is nothing to go on")
    }
}

/// Answers topic neighbours from a list, and records what it was asked for.
private final class StubTopics: TelevisionTopicNeighbors, @unchecked Sendable {
    private let lock = NSLock()
    private let neighbors: [TopicNeighbor]
    private var asked: [[TopicItem]] = []

    init(_ neighbors: [TopicNeighbor]) { self.neighbors = neighbors }

    var requests: [[TopicItem]] { lock.withLock { asked } }

    func topicNeighbors(of items: [TopicItem], limit: Int) async throws -> [TopicNeighbor] {
        lock.withLock { asked.append(items) }
        return neighbors.filter { items.contains($0.anchor) }
    }
}
