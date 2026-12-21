import Foundation
import SwiftData
import Art2SlopCore
import XCTest
@testable import Art2SlopFeature

/// Details written from transcripts: the queue's details step over an
/// in-memory core store, the extractive writer, and the library's copy.
final class TelevisionDetailsTests: XCTestCase {
    func makeContent(_ names: [String]) async throws -> TelevisionContentLibrary {
        let store = try TelevisionStore()
        try await store.bootstrap(device: TelevisionTranscriptionTests.device)
        let content = TelevisionContentLibrary(
            store: store, documentsDirectory: TelevisionTranscriptionTests.documents,
            device: TelevisionTranscriptionTests.device
        )
        try await content.mirror(names.map { name in
            MediaRecord(
                relativePath: name, title: (name as NSString).deletingPathExtension, fileSizeBytes: 1_000,
                contentModified: Date(timeIntervalSince1970: 1_700_000_000),
                probe: .playable(durationMilliseconds: 60_000, hasVideo: true, hasAudio: nil)
            )
        })
        return content
    }

    func history(_ content: TelevisionContentLibrary, _ path: String) async throws -> [String] {
        let id = try await content.store.mediaID(at: path)
        let mediaID = try XCTUnwrap(id)
        return try await content.store.transcriptionHistory(mediaID: mediaID).map(\.rawValue)
    }

    func testEachNewTranscriptGetsItsDetailsAndCompletesItsWorkflow() async throws {
        let content = try await makeContent(["Rain.m4a"])
        let describer = ScriptedDescriber(.success(TelevisionWrittenDetails(
            details: MediaDetails(title: "Rain on a Tin Roof", abstract: "Rain falls all night.", funFact: "Tin rings."),
            model: .foundationModels
        )))
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: ScriptedTranscriber(["Rain.m4a": .success(.lines("Rain on the roof."))]),
            describer: describer
        )

        let outcomes = await queue.drain()

        XCTAssertEqual(outcomes, [.transcribed(words: 4), .described(.foundationModels)])
        XCTAssertEqual(describer.transcripts.map(\.title), ["Rain"])
        XCTAssertEqual(describer.transcripts.first?.text, "Rain on the roof.")
        let stored = try await content.store.storedDetails()
        XCTAssertEqual(stored.map(\.title), ["Rain on a Tin Roof"])
        XCTAssertEqual(stored.first?.abstract, "Rain falls all night.")
        let events = try await history(content, "Rain.m4a")
        XCTAssertEqual(events, ["start", "transcribed", "summarized"])
        let again = await queue.drain()
        XCTAssertEqual(again, [], "A described file is done")
    }

    func testAFailedDetailsStepIsRetriedFromTheStoredTranscript() async throws {
        let content = try await makeContent(["Rain.m4a"])
        let transcriber = ScriptedTranscriber(["Rain.m4a": .success(.lines("Rain on the roof."))])
        let describer = ScriptedDescriber(.failure)
        let queue = TelevisionTranscriptionQueue(content: content, transcriber: transcriber, describer: describer)

        let first = await queue.drain()
        XCTAssertEqual(first, [.transcribed(words: 4), .failed])

        describer.answer = .success(TelevisionWrittenDetails(details: MediaDetails(abstract: "Rain."), model: .extractive))
        let second = await queue.drain()

        XCTAssertEqual(second, [.described(.extractive)])
        XCTAssertEqual(transcriber.requests, ["Rain.m4a"], "The transcript is not made again")
        let events = try await history(content, "Rain.m4a")
        XCTAssertEqual(events, ["start", "transcribed", "failed", "retry", "start", "transcribed", "summarized"])
    }

    func testACancelledDetailsStepWaitsSummarizing() async throws {
        let content = try await makeContent(["Rain.m4a"])
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: ScriptedTranscriber(["Rain.m4a": .success(.lines("Rain on the roof."))]),
            describer: ScriptedDescriber(.cancelled)
        )

        let outcomes = await queue.drain()

        XCTAssertEqual(outcomes, [.transcribed(words: 4), .deferred])
        let waiting = try await content.store.pendingSummaries()
        XCTAssertEqual(waiting.map(\.state), [.summarizing])
    }

    func testTheExtractiveSummaryKeepsTheTranscriptsMostTellingSentencesInOrder() {
        let transcript = TelevisionTranscriptText(title: "Harbor", seriesName: nil, locale: "en-US", segments: [
            "Good evening.",
            "The harbor fills with fishing boats as the tide comes in.",
            "Fishing boats from the harbor sail out again before the tide turns.",
            "Thanks for watching.",
            "Every evening the tide brings the fishing boats back to the harbor.",
            "Goodbye.",
        ].enumerated().map { index, text in
            TranscriptSegment(startMilliseconds: Int64(index) * 3_000, endMilliseconds: Int64(index + 1) * 3_000, text: text)
        })

        let details = TelevisionExtractiveDetails.write(transcript)

        let abstract = try? XCTUnwrap(details.abstract)
        XCTAssertNil(details.title, "Only Apple Intelligence writes titles")
        XCTAssertFalse(abstract?.contains("Thanks for watching") ?? true, "Short sentences are left out")
        let sentences = TelevisionExtractiveDetails.sentences(in: abstract ?? "")
        XCTAssertLessThanOrEqual(sentences.count, 3)
        let order = sentences.compactMap { sentence in transcript.segments.firstIndex { $0.text == sentence } }
        XCTAssertEqual(order, order.sorted(), "In the transcript's order")
        XCTAssertTrue(details.keywords.allSatisfy { $0.kind == .topic && $0.weight > 0 && $0.weight <= 1 })
    }

    func testNamesComeFirstAndKeywordsAppearOnce() {
        let names = [MediaKeyword(keyword: "Lisbon", kind: .place, weight: 1)]
        let topics = [
            MediaKeyword(keyword: "lisbon", kind: .topic, weight: 1),
            MediaKeyword(keyword: "trams", kind: .topic, weight: 0.5),
        ] + (1...10).map { MediaKeyword(keyword: "topic \($0)", kind: .topic, weight: 0.1) }

        let merged = TelevisionExtractiveDetails.merge(names: names, topics: topics)

        XCTAssertEqual(merged.prefix(2).map(\.keyword), ["Lisbon", "trams"])
        XCTAssertEqual(merged.count, 8)
    }

    @MainActor
    func testIndexingCopiesDetailsIntoTheLibraryForItsScreens() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionDetailsTests-" + UUID().uuidString, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("media fixture".utf8).write(to: documents.appendingPathComponent("Show - S01E02.mp4"))
        let dataManager = DataManager(
            fileManager: .default, container: try TelevisionLibraryStore.makeContainer(at: nil),
            documentsDirectory: documents, artworkDirectory: root.appendingPathComponent("Artwork", isDirectory: true)
        )
        let episodes = try await dataManager.getTelevisionEpisodes()
        _ = try await dataManager.probePendingMedia(using: PlayableProber(), settleInterval: 0)
        let service = TelevisionContentService(
            storeURL: root.appendingPathComponent("TelevisionCore.sqlite"), documentsDirectory: documents,
            transcriber: ScriptedTranscriber(["Show - S01E02.mp4": .success(.lines("They move in together."))]),
            describer: ScriptedDescriber(.success(TelevisionWrittenDetails(
                details: MediaDetails(title: "Moving In", abstract: "They move in together."), model: .foundationModels
            )))
        )
        let indexing = DataManagerContentIndexing(dataManager: dataManager, service: service, authorize: { true })
        let recorder = IndexingRecorder()

        await indexing.indexLibrary(update: { recorder.statuses.append($0) }, detailsChanged: { recorder.changes += 1 })

        XCTAssertEqual(recorder.statuses.last, TelevisionTranscriptStatus(transcribed: 1))
        XCTAssertEqual(recorder.changes, 1, "The copy changed once, at the end")
        let (_, enriched) = try await dataManager.getTelevisionEpisodeDetails(from: episodes)
        XCTAssertEqual(enriched.map(\.title), ["Moving In"])
        XCTAssertEqual(enriched.first?.summary, "They move in together.")

        await indexing.indexLibrary(update: { _ in }, detailsChanged: { recorder.changes += 1 })
        XCTAssertEqual(recorder.changes, 1, "Nothing new, nothing copied")
    }
}

/// Every file is a playable 30-second video.
private struct PlayableProber: TelevisionMediaProbing {
    func probe(_ url: URL) async -> TelevisionProbeResult {
        TelevisionProbeResult(
            status: .playable, duration: 30, hasVideo: true, artworkUrl: nil,
            attributes: TelevisionFileAttributes(of: url)
        )
    }
}

/// Answers every transcript the same way, and keeps what it was given.
final class ScriptedDescriber: TelevisionDetailsWriting, @unchecked Sendable {
    enum Answer {
        case success(TelevisionWrittenDetails)
        case failure
        case cancelled
    }

    private let lock = NSLock()
    private var current: Answer
    private var given: [TelevisionTranscriptText] = []

    init(_ answer: Answer) {
        current = answer
    }

    var answer: Answer {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    var transcripts: [TelevisionTranscriptText] { lock.withLock { given } }

    func write(_ transcript: TelevisionTranscriptText) async throws -> TelevisionWrittenDetails {
        let answer = lock.withLock { () -> Answer in
            given.append(transcript)
            return current
        }
        switch answer {
        case let .success(details): return details
        case .failure: throw TelevisionTranscriptionFailure.unreadable("the writer failed")
        case .cancelled: throw CancellationError()
        }
    }
}

/// What indexing reported, kept on the main actor.
@MainActor
private final class IndexingRecorder {
    var statuses: [TelevisionTranscriptStatus] = []
    var changes = 0
}
