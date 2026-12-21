import Foundation
import LocalAnalytics
import Art2SlopCore
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

/// Search over what is said, with the core's segment index in an in-memory
/// store, and over plain files' titles.
final class TelevisionTranscriptSearchTests: XCTestCase {
    static let documents = URL(fileURLWithPath: "/search-fixtures", isDirectory: true)
    static let episodeName = "Show - S01E02.mp4"

    let episode = TelevisionSearchDocument(
        id: "file:episode", series: "Show", season: 1, episode: 2, title: "", summary: "",
        localURL: TelevisionTranscriptSearchTests.documents.appendingPathComponent(TelevisionTranscriptSearchTests.episodeName)
    )

    var rain: TelevisionSearchDocument {
        get throws {
            let file = try XCTUnwrap(TelevisionMediaFile(at: Self.documents.appendingPathComponent("Rain.m4a")))
            return TelevisionSearchDocument(file: file)
        }
    }

    /// A store holding the episode and Rain.m4a, each with a transcript.
    func makeContent() async throws -> TelevisionContentLibrary {
        let store = try TelevisionStore()
        try await store.bootstrap(device: TelevisionTranscriptionTests.device)
        let content = TelevisionContentLibrary(store: store, documentsDirectory: Self.documents,
                                               device: TelevisionTranscriptionTests.device)
        try await content.mirror([Self.episodeName, "Rain.m4a", "Elsewhere.mp4"].map { name in
            MediaRecord(relativePath: name, title: (name as NSString).deletingPathExtension, fileSizeBytes: 1_000,
                        contentModified: Date(timeIntervalSince1970: 1_700_000_000),
                        probe: .playable(durationMilliseconds: 600_000, hasVideo: true, hasAudio: true))
        })
        try await transcribe(content, Self.episodeName, [
            (0, "Morning in the city."), (61_000, "I need a coffee before the rain starts."), (90_000, "Rain again."),
        ])
        try await transcribe(content, "Rain.m4a", [(1_500, "Rain."), (3_723_000, "The rain stops."), (3_730_000, "A tin roof.")])
        try await transcribe(content, "Elsewhere.mp4", [(0, "Rain somewhere else.")])
        return content
    }

    func transcribe(_ content: TelevisionContentLibrary, _ path: String, _ lines: [(Int64, String)]) async throws {
        let found = try await content.store.mediaID(at: path)
        let mediaID = try XCTUnwrap(found)
        try await content.store.saveTranscript(
            mediaID: mediaID, locale: "en-US", engine: .speechAnalyzer,
            segments: lines.map { TranscriptSegment(startMilliseconds: $0.0, endMilliseconds: $0.0 + 2_000, text: $0.1) },
            at: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    func testSaidInGivesTheLineAndPlaysFromJustBeforeIt() async throws {
        let service = TelevisionSearchService(transcripts: try await makeContent())

        let result = try await service.search(.init(query: "COFFEE", local: [episode, try rain]), analytics: nil)

        XCTAssertEqual(result.localCount, 0, "No title or summary says coffee")
        XCTAssertEqual(result.said.map(\.document.id), [episode.id])
        let match = try XCTUnwrap(result.said.first)
        XCTAssertEqual(match.line, "I need a coffee before the rain starts.")
        XCTAssertEqual(match.start, 61)
        let video = try XCTUnwrap(TelevisionEpisode(at: Self.documents.appendingPathComponent(Self.episodeName)))
        let frame = try XCTUnwrap(match.frame(for: .episode(video)))
        XCTAssertEqual(frame.transcript.text, "Morning in the city.\nI need a coffee before the rain starts.\nRain again.")
        XCTAssertEqual(frame.transcript.selectedText, match.line)
        XCTAssertEqual(frame.seconds, match.start)
        XCTAssertEqual(match.playbackStart, 59)
        XCTAssertEqual(match.when, "At 1:01")
        XCTAssertNil(match.title, "An episode without a written title shows its series and code")
        XCTAssertEqual(result.saidCount, 1)
        XCTAssertFalse(result.saidCountIsPartial)
        XCTAssertFalse(result.transcriptsUnavailable)
    }

    func testTokensAndEpisodeCodesNarrowWhatIsSaid() async throws {
        let service = TelevisionSearchService(transcripts: try await makeContent())
        let local = [episode, try rain]

        let all = try await service.search(.init(query: "rain", local: local), analytics: nil)
        XCTAssertEqual(Set(all.said.map(\.document.id)), [episode.id, try rain.id],
                       "Elsewhere.mp4 is not in the library the screen shows")
        let rainMatch = try XCTUnwrap(all.said.first { $0.document.id == (try? rain.id) })
        XCTAssertEqual(rainMatch.title, "Rain")
        XCTAssertEqual(rainMatch.line, "Rain.", "The shortest matching line ranks best")
        XCTAssertEqual(rainMatch.matchingLines, 2)
        XCTAssertEqual(rainMatch.playbackStart, 0, "Never before the start")

        let series = try await service.search(.init(query: "rain", local: local, tokens: [.series("Show")]), analytics: nil)
        XCTAssertEqual(series.said.map(\.document.id), [episode.id])
        let coded = try await service.search(.init(query: "s01e02 rain", local: local), analytics: nil)
        XCTAssertEqual(coded.said.map(\.document.id), [episode.id])
        let other = try await service.search(.init(query: "s01e03 rain", local: local), analytics: nil)
        XCTAssertTrue(other.said.isEmpty)
        let apart = try await service.search(.init(query: "tin stops", local: local), analytics: nil)
        XCTAssertTrue(apart.said.isEmpty, "Every word in one line")
    }

    func testOnlyWordsAreLookedForInWhatIsSaid() async throws {
        let transcripts = RecordingTranscripts()
        let service = TelevisionSearchService(transcripts: transcripts)

        _ = try await service.search(.init(query: "s01e02", local: [episode]), analytics: nil)
        _ = try await service.search(.init(query: " ", local: [episode], tokens: [.series("Show")]), analytics: nil)
        _ = try await service.search(.init(query: "Season 1 Café!", local: [episode]), analytics: nil)

        XCTAssertEqual(transcripts.requests, ["cafe"])
        XCTAssertTrue(transcripts.wordRequests.isEmpty, "Season 1 narrows the search, so no words are offered")

        _ = try await service.search(.init(query: "caf", local: [episode]), analytics: nil)
        _ = try await service.search(.init(query: "caf", local: [episode], tokens: [.series("Show")]), analytics: nil)
        XCTAssertEqual(transcripts.wordRequests, ["caf"])
    }

    func testSaidWordsCompleteTheWordBeingTyped() async throws {
        let service = TelevisionSearchService(transcripts: try await makeContent())

        let result = try await service.search(.init(query: "need cof", local: [episode, try rain]), analytics: nil)

        let said = result.suggestions.filter { $0.detail == "Said" }
        XCTAssertEqual(said.map(\.query), ["need coffee"])
        XCTAssertEqual(said.first?.reason, "In your videos and audio")
        XCTAssertNil(said.first?.token)
        let typed = try await service.search(.init(query: "coffee", local: [episode]), analytics: nil)
        XCTAssertFalse(typed.suggestions.contains { $0.detail == "Said" }, "The word as typed is not offered")
    }

    func testCompletingReplacesOnlyTheWordBeingTyped() {
        XCTAssertEqual(TelevisionSaidWords.completing("cof", with: "coffee"), "coffee")
        XCTAssertEqual(TelevisionSaidWords.completing("Cold CAF", with: "cafe"), "Cold cafe")
        XCTAssertEqual(TelevisionSaidWords.completing("s01e02 rai", with: "rain"), "s01e02 rain")
        XCTAssertNil(TelevisionSaidWords.completing("cof ", with: "coffee"))
        XCTAssertNil(TelevisionSaidWords.completing("", with: "coffee"))
    }

    func testSaidWordsFollowTheOtherSuggestionsWithinTheLimit() {
        func suggestion(_ query: String) -> TelevisionSearchSuggestion {
            .init(id: query, query: query, title: query, detail: "Series", reason: "In your library", hasLocalMatch: true)
        }
        let others = (1...8).map { suggestion("Show \($0)") }
        let said = TelevisionSaidWords.suggestions(for: "sho", words: ["show", "shore", "shout", "shower"])

        let merged = TelevisionSaidWords.merge(others, said: said, limit: 8)

        XCTAssertEqual(merged.map(\.query), ["Show 1", "Show 2", "Show 3", "Show 4", "Show 5", "show", "shore", "shout"])
        let known = TelevisionSaidWords.merge([suggestion("Shore")], said: said, limit: 8)
        XCTAssertEqual(known.map(\.query), ["Shore", "show", "shout", "shower"], "A word already suggested is not repeated")
    }

    func testAnEarlierSearchFoundOnlyInWhatIsSaidIsSuggestedAgain() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let index = TelevisionSearchIndex(local: [episode], catalogue: [])
        let found = TelevisionSearchSignals(searches: [.init(value: "coffee", count: 2, lastUsed: now, foundSaid: true)])
        let notFound = TelevisionSearchSignals(searches: [.init(value: "coffee", count: 2, lastUsed: now)])

        let suggestions = try index.search("cof", signals: found, now: now).suggestions
        XCTAssertEqual(suggestions.map(\.query), ["coffee"])
        XCTAssertEqual(suggestions.first?.reason, "Searched before")
        XCTAssertTrue(try index.search("cof", signals: notFound, now: now).suggestions.isEmpty,
                      "Nothing in the library matches it any more")
    }

    func testTheServiceReadsEarlierSearchesFromTheLog() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.logTelevisionEvent(
            .search(searchTerm: "coffee", tokenCount: 0, resultCount: 0, transcriptResultCount: 1),
            at: Date().addingTimeInterval(-60)
        )
        let service = TelevisionSearchService()

        let result = try await service.search(.init(query: "", local: [episode]), analytics: analytics)

        XCTAssertFalse(result.historyUnavailable)
        XCTAssertTrue(result.suggestions.contains { $0.query == "coffee" && $0.reason == "Searched before" })
    }

    func testTitlesStillMatchWhenTranscriptsCannotBeSearched() async throws {
        let service = TelevisionSearchService(transcripts: FailingTranscripts())

        let result = try await service.search(.init(query: "rain", local: [episode, try rain]), analytics: nil)

        XCTAssertTrue(result.transcriptsUnavailable)
        XCTAssertTrue(result.said.isEmpty)
        XCTAssertEqual(result.local.map(\.id), [try rain.id])
    }

    func testPlainFilesAreFoundByTitleAndLabelledByKind() throws {
        let index = TelevisionSearchIndex(local: [episode, try rain], catalogue: [])

        let result = try index.search("rai")
        XCTAssertEqual(result.local.map(\.id), [try rain.id])
        XCTAssertEqual(result.local.first?.detail, "Audio")
        XCTAssertEqual(result.local.first?.completion, "Rain")
        let suggestion = try XCTUnwrap(result.suggestions.first { $0.query == "Rain" })
        XCTAssertNil(suggestion.token, "A file has no series or episode to filter by")
        XCTAssertEqual(suggestion.detail, "Audio")
        XCTAssertTrue(try index.search("rain", tokens: [.series("Show")]).local.isEmpty)
        XCTAssertEqual(episode.detail, "Show · S01E02")
    }

    @MainActor
    func testChoosingAFileOrALineRecordsWhereItCameFrom() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        let model = TelevisionSearchModel(debounceNanoseconds: 0)

        model.select(try rain, analytics: analytics, source: .transcriptSearch)
        model.select(episode, analytics: analytics)
        await model.flushEvents()

        let kinds = try await analytics.parameterUsage(event: "select_content", parameter: "content_type", since: .distantPast)
        XCTAssertEqual(Set(kinds.map(\.value)), ["media", "episode"])
        let sources = try await analytics.parameterUsage(event: "select_content", parameter: "source", since: .distantPast)
        XCTAssertEqual(Set(sources.map(\.value)), ["transcript_search", "library_search"])
        let series = try await analytics.parameterUsage(event: "select_content", parameter: "series_name", since: .distantPast)
        XCTAssertEqual(series.map(\.value), ["Show"], "A file has no series")
    }

    func testTimestampsReadAsAClock() {
        XCTAssertEqual(TelevisionSaidMatch.timestamp(0), "0:00")
        XCTAssertEqual(TelevisionSaidMatch.timestamp(7.9), "0:07")
        XCTAssertEqual(TelevisionSaidMatch.timestamp(754), "12:34")
        XCTAssertEqual(TelevisionSaidMatch.timestamp(3_723), "1:02:03")
        XCTAssertEqual(TelevisionSaidMatch.timestamp(-3), "0:00")
        XCTAssertEqual(TelevisionSaidMatch.timestamp(.nan), "0:00")
    }
}

/// Records what it is asked to look for and finds nothing.
private final class RecordingTranscripts: TelevisionTranscriptSearching, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var completed: [String] = []

    var requests: [String] { lock.withLock { recorded } }
    var wordRequests: [String] { lock.withLock { completed } }

    func lines(matching text: String, limit: Int) async throws -> [TelevisionTranscriptLine] {
        lock.withLock { recorded.append(text) }
        return []
    }

    func words(completing text: String, limit: Int) async throws -> [String] {
        lock.withLock { completed.append(text) }
        return []
    }
}

private struct FailingTranscripts: TelevisionTranscriptSearching {
    struct Unavailable: Error {}

    func lines(matching text: String, limit: Int) async throws -> [TelevisionTranscriptLine] {
        throw Unavailable()
    }

    func words(completing text: String, limit: Int) async throws -> [String] {
        throw Unavailable()
    }
}
