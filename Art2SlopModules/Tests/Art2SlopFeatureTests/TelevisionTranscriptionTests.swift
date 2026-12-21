import Foundation
import SwiftData
import Art2SlopCore
import XCTest
@testable import Art2SlopFeature

/// The transcription queue over an in-memory core store, with a transcriber
/// that answers from a table: no speech framework, audio or permission.
final class TelevisionTranscriptionTests: XCTestCase {
    static let device = AnalyticsDevice(
        timeZoneOffsetSeconds: 0, appID: "com.muttniks.art2slop", appVersion: "1.0", category: "mobile",
        operatingSystem: "iOS", operatingSystemVersion: "26.0", language: "en-us"
    )
    static let documents = URL(fileURLWithPath: "/transcription-fixtures", isDirectory: true)

    func makeContent(_ names: [String]) async throws -> TelevisionContentLibrary {
        let store = try TelevisionStore()
        try await store.bootstrap(device: Self.device)
        let content = TelevisionContentLibrary(store: store, documentsDirectory: Self.documents, device: Self.device)
        try await content.mirror(names.map { name in
            MediaRecord(
                relativePath: name, title: (name as NSString).deletingPathExtension, fileSizeBytes: 1_000,
                contentModified: Date(timeIntervalSince1970: 1_700_000_000),
                probe: .playable(durationMilliseconds: 60_000, hasVideo: true, hasAudio: nil)
            )
        })
        return content
    }

    func mediaID(_ content: TelevisionContentLibrary, _ path: String) async throws -> String {
        let id = try await content.store.mediaID(at: path)
        return try XCTUnwrap(id)
    }

    func testADrainTranscribesEachFileAndLeavesItSummarizing() async throws {
        let content = try await makeContent(["Rain.m4a", "Waves.mp4"])
        let transcriber = ScriptedTranscriber([
            "Rain.m4a": .success(.lines("Rain on the roof.")),
            "Waves.mp4": .success(.lines("Waves on the shore.", "Gulls overhead.")),
        ])
        let queue = TelevisionTranscriptionQueue(content: content, transcriber: transcriber)

        let outcomes = await queue.drain()

        XCTAssertEqual(outcomes, [.transcribed(words: 4), .transcribed(words: 6)])
        XCTAssertEqual(transcriber.requests, ["Rain.m4a", "Waves.mp4"])
        let status = try await content.status()
        XCTAssertEqual(status, TelevisionTranscriptStatus(transcribed: 2))
        let waves = try await mediaID(content, "Waves.mp4")
        let workflow = try await content.store.activeWorkflow(TranscriptionWorkflow.self, subjectID: waves)
        XCTAssertEqual(workflow?.state, .summarizing, "Details are the next step")
        let matches = try await content.store.fetch(.searchSuggestions, [
            "fts_query": .text("\"gulls\"*"), "like_prefix": .text("gulls%"),
            "now_us": .integer(unixMicroseconds(Date())), "limit": .integer(10),
        ])
        XCTAssertEqual(matches.values("media_id").compactMap(\.string), [waves], "Search reads the transcript")
    }

    func testNoAudioNoSpeechAndOtherLanguagesAreSkippedForGood() async throws {
        let content = try await makeContent(["Quiet.mov", "Silent.mov", "Talk.mp4"])
        let transcriber = ScriptedTranscriber([
            "Quiet.mov": .success(.lines()),
            "Silent.mov": .failure(.noAudio),
            "Talk.mp4": .failure(.unsupportedLanguage),
        ])
        let queue = TelevisionTranscriptionQueue(content: content, transcriber: transcriber)

        let first = await queue.drain()
        let second = await queue.drain()

        XCTAssertEqual(first, [.skipped, .skipped, .skipped])
        XCTAssertEqual(second, [], "A skipped file is not tried again")
        let status = try await content.status()
        XCTAssertEqual(status, TelevisionTranscriptStatus(skipped: 3))
    }

    func testAFileWaitsWhileRecognitionCannotRunAndTheDrainStops() async throws {
        let content = try await makeContent(["A.mp4", "B.mp4"])
        let transcriber = ScriptedTranscriber(["A.mp4": .failure(.notReady("no model yet"))])
        let queue = TelevisionTranscriptionQueue(content: content, transcriber: transcriber)

        let waiting = await queue.drain()

        XCTAssertEqual(waiting, [.deferred])
        XCTAssertEqual(transcriber.requests, ["A.mp4"], "Nothing else could run either")
        let status = try await content.status()
        XCTAssertEqual(status, TelevisionTranscriptStatus(waiting: 2))

        transcriber.answer("A.mp4", .success(.lines("Now it works.")))
        transcriber.answer("B.mp4", .success(.lines("And so does this.")))
        let later = await queue.drain()
        XCTAssertEqual(later, [.transcribed(words: 3), .transcribed(words: 4)])
    }

    func testAFailedFileIsTriedAgainByTheNextDrain() async throws {
        let content = try await makeContent(["A.mp4", "B.mp4"])
        let transcriber = ScriptedTranscriber([
            "A.mp4": .failure(.unreadable("damaged")),
            "B.mp4": .success(.lines("Fine.")),
        ])
        let queue = TelevisionTranscriptionQueue(content: content, transcriber: transcriber)

        let first = await queue.drain()
        XCTAssertEqual(first, [.failed, .transcribed(words: 1)], "A failure does not stop the drain")
        let afterFailure = try await content.status()
        XCTAssertEqual(afterFailure, TelevisionTranscriptStatus(transcribed: 1, failed: 1))

        transcriber.answer("A.mp4", .success(.lines("Repaired.")))
        let second = await queue.drain()
        XCTAssertEqual(second, [.transcribed(words: 1)])
        let a = try await mediaID(content, "A.mp4")
        let active = try await content.store.activeWorkflow(TranscriptionWorkflow.self, subjectID: a)
        let instanceID = try XCTUnwrap(active?.instanceID)
        let history = try await content.store.fetch(.workflowHistory, ["instance_id": .text(instanceID)])
        XCTAssertEqual(history.values("event").compactMap(\.string), ["start", "failed", "retry", "start", "transcribed"])
    }

    func testWorkLeftTranscribingByARelaunchStartsOver() async throws {
        let content = try await makeContent(["A.mp4"])
        let a = try await mediaID(content, "A.mp4")
        guard case let .created(witness) = try await content.store.createWorkflow(TranscriptionWorkflow.self, subjectID: a) else {
            return XCTFail("A new transcription workflow")
        }
        _ = try await content.store.applyWorkflow(
            TranscriptionWorkflow.self, .start, instanceID: witness.instanceID, witness: witness, device: Self.device
        )
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: ScriptedTranscriber(["A.mp4": .success(.lines("Back again."))])
        )

        let outcomes = await queue.drain()

        XCTAssertEqual(outcomes, [.transcribed(words: 2)])
        let history = try await content.store.fetch(.workflowHistory, ["instance_id": .text(witness.instanceID)])
        XCTAssertEqual(history.values("event").compactMap(\.string), ["start", "deferred", "start", "transcribed"])
    }

    func testACancelledAttemptWaitsForTheNextDrain() async throws {
        let content = try await makeContent(["A.mp4", "B.mp4"])
        let transcriber = ScriptedTranscriber(["A.mp4": .cancelled])
        let queue = TelevisionTranscriptionQueue(content: content, transcriber: transcriber)

        let outcomes = await queue.drain()

        XCTAssertEqual(outcomes, [.deferred])
        let status = try await content.status()
        XCTAssertEqual(status, TelevisionTranscriptStatus(waiting: 2))
    }

    func testErrorsMapOntoTheWorkflow() {
        func classify(_ error: Error, cancelled: Bool = false) -> TelevisionTranscriptionQueue.Outcome {
            TelevisionTranscriptionQueue.classify(error, cancelled: cancelled).0
        }
        XCTAssertEqual(classify(TelevisionTranscriptionFailure.noAudio), .skipped)
        XCTAssertEqual(classify(TelevisionTranscriptionFailure.unsupportedLanguage), .skipped)
        XCTAssertEqual(classify(TelevisionTranscriptionFailure.notReady("later")), .deferred)
        XCTAssertEqual(classify(TelevisionTranscriptionFailure.unreadable("bad")), .failed)
        XCTAssertEqual(classify(TelevisionTranscriptionFailure.unreadable("cut off"), cancelled: true), .deferred)
        XCTAssertEqual(classify(CancellationError()), .deferred)
        XCTAssertEqual(classify(URLError(.unknown)), .failed)
        XCTAssertEqual(TelevisionTranscriptionQueue.eventsToStart(from: .summarizing), [.failed, .retry, .start])
    }

    @MainActor
    func testTheLibraryMirrorsEachFileInDocumentsOnce() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionTranscriptionTests-" + UUID().uuidString, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Show - S01E02.mp4", "Rain.m4a"] {
            try Data("media fixture: \(name)".utf8).write(to: documents.appendingPathComponent(name))
        }
        let dataManager = DataManager(
            fileManager: .default, container: try TelevisionLibraryStore.makeContainer(at: nil),
            documentsDirectory: documents, artworkDirectory: root.appendingPathComponent("Artwork", isDirectory: true)
        )
        _ = try await dataManager.getTelevisionEpisodes()
        _ = try await dataManager.getMediaFiles()

        let records = try await dataManager.library.contentRecords(in: documents)

        XCTAssertEqual(records.map(\.relativePath).sorted(), ["Rain.m4a", "Show - S01E02.mp4"])
        let episode = try XCTUnwrap(records.first { $0.relativePath == "Show - S01E02.mp4" })
        XCTAssertEqual(episode.title, "Show - S01E02")
        XCTAssertEqual(episode.episode?.seriesName, "Show")
        XCTAssertEqual(episode.episode?.seasonNumber, 1)
        XCTAssertEqual(episode.episode?.episodeNumber, 2)
        XCTAssertEqual(episode.probe, .pending, "Not probed yet")
        XCTAssertEqual(records.first { $0.relativePath == "Rain.m4a" }?.episode, nil)

        let store = try TelevisionStore()
        try await store.reconcileLibrary(records)
        let pending = try await store.pendingTranscriptions()
        XCTAssertEqual(pending, [], "Nothing is transcribed before it is probed")
        let mirrored = try await store.mediaID(at: "Show - S01E02.mp4")
        XCTAssertNotNil(mirrored)
    }
}

/// Answers each file by name; the answer can change between drains.
final class ScriptedTranscriber: TelevisionTranscribing, @unchecked Sendable {
    enum Answer {
        case success(TelevisionTranscript)
        case failure(TelevisionTranscriptionFailure)
        case cancelled
    }

    private let lock = NSLock()
    private var answers: [String: Answer]
    private var asked: [String] = []

    init(_ answers: [String: Answer]) {
        self.answers = answers
    }

    var requests: [String] { lock.withLock { asked } }

    func answer(_ name: String, _ answer: Answer) {
        lock.withLock { answers[name] = answer }
    }

    func transcribe(_ url: URL) async throws -> TelevisionTranscript {
        let name = url.lastPathComponent
        let answer = lock.withLock { () -> Answer? in
            asked.append(name)
            return answers[name]
        }
        switch answer {
        case let .success(transcript)?: return transcript
        case let .failure(failure)?: throw failure
        case .cancelled?: throw CancellationError()
        case nil: throw TelevisionTranscriptionFailure.unreadable("no answer for \(name)")
        }
    }
}

extension TelevisionTranscript {
    /// Lines two seconds apart, in English, from SpeechAnalyzer.
    static func lines(_ lines: String...) -> TelevisionTranscript {
        TelevisionTranscript(locale: "en-US", engine: .speechAnalyzer, segments: lines.enumerated().map { index, text in
            TranscriptSegment(startMilliseconds: Int64(index) * 2_000, endMilliseconds: Int64(index + 1) * 2_000, text: text)
        })
    }
}
