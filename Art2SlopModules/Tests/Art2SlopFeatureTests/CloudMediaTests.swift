import Foundation
import Art2SlopCore
import XCTest
@testable import Art2SlopFeature

final class CloudMediaTests: XCTestCase {
    private static let abcSHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private static let hit = CloudMediaTranscript(
        locale: "en-US", engine: "speech_analyzer", segments: [.init(startMs: 500, endMs: 1200, text: "A cloud hit")]
    )

    private func library(_ files: [String: String]) async throws -> TelevisionContentLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let device = TelevisionTranscriptionTests.device
        let store = try TelevisionStore()
        try await store.bootstrap(device: device)
        let library = TelevisionContentLibrary(store: store, documentsDirectory: root, device: device)
        let records = try files.map { name, text in
            let bytes = Data(text.utf8)
            let url = root.appendingPathComponent(name)
            try bytes.write(to: url)
            let date = try XCTUnwrap(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            return MediaRecord(
                relativePath: name, title: "Pilot",
                episode: .init(seriesName: "The Show", seasonNumber: 1, episodeNumber: 1, key: name),
                fileSizeBytes: Int64(bytes.count), contentModified: date,
                probe: .playable(durationMilliseconds: 6_000, hasVideo: true, hasAudio: true)
            )
        }
        try await library.mirror(records)
        return library
    }

    func testHitsSkipBothPermissionAndSpeechAndUseTheNormalStore() async throws {
        let content = try await library(["Private name.mp4": "abc"])
        let remote = MediaServer(hits: [Self.abcSHA256: Self.hit])
        let transcriber = ScriptedTranscriber([:])
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: transcriber, exchange: CloudMediaExchange { remote }
        )
        let outcomes = await queue.drain(authorize: { XCTFail("Unexpected speech prompt"); return false })
        XCTAssertEqual(outcomes, [.transcribed(words: 3)])
        XCTAssertTrue(transcriber.requests.isEmpty)
        let ids = try await content.store.mediaID(at: "Private name.mp4")
        let id = try XCTUnwrap(ids)
        let lines = try await content.store.transcriptSegments(mediaID: id)
        XCTAssertEqual(lines, Self.hit.local?.segments)
        let history = try await content.store.transcriptionHistory(mediaID: id)
        XCTAssertEqual(history, [.start, .transcribed])
        let reads = await remote.lookups
        XCTAssertEqual(reads, [Self.abcSHA256])
        let uploads = await remote.uploads
        XCTAssertEqual(uploads.count, 1)
        let record = try XCTUnwrap(uploads.first)
        XCTAssertEqual(record.seriesName, "The Show")
        XCTAssertEqual(record.episode, 1)
        XCTAssertNil(record.transcript, "Never echo a downloaded transcript back to the server")
        let encoded = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertFalse(encoded.contains("Private name"))
        XCTAssertFalse(encoded.contains(id))
    }

    func testMalformedHitFallsBackToLocalAndUploadsTheFinishedTranscript() async throws {
        let content = try await library(["Clip.mp4": "abc"])
        let remote = MediaServer(hits: [Self.abcSHA256: .init(
            locale: "en-US", engine: "speech_analyzer", segments: [.init(startMs: 9, endMs: 2, text: "invalid")]
        )])
        let local = ScriptedTranscriber(["Clip.mp4": .success(.lines("Recognized locally"))])
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: local, exchange: CloudMediaExchange { remote }
        )
        let outcomes = await queue.drain(authorize: { true })
        XCTAssertEqual(outcomes, [.transcribed(words: 2)])
        XCTAssertEqual(local.requests, ["Clip.mp4"])
        let uploads = await remote.uploads
        XCTAssertEqual(uploads.first?.transcript?.segments.first?.text, "Recognized locally")
    }

    func testDeniedSpeechLeavesMissWaitingWithoutBlockingALaterHit() async throws {
        let content = try await library(["A.mp4": "different", "B.mp4": "abc"])
        let remote = MediaServer(hits: [Self.abcSHA256: Self.hit])
        let local = ScriptedTranscriber([:])
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: local, exchange: CloudMediaExchange { remote }
        )
        await queue.drain(authorize: { false })
        let status = try await content.status()
        XCTAssertEqual(status, TelevisionTranscriptStatus(transcribed: 1, waiting: 1))
        XCTAssertTrue(local.requests.isEmpty)
        let uploads = await remote.uploads
        XCTAssertEqual(uploads.count, 2)
        XCTAssertTrue(uploads.allSatisfy { $0.transcript == nil })
    }

    func testOfflineWorkUploadsOnConnectionAndRetriesOnlyUnacknowledgedRevisions() async throws {
        let content = try await library(["Clip.mp4": "abc"])
        let remote = MediaServer(enabled: false)
        let exchange = CloudMediaExchange { remote }
        let queue = TelevisionTranscriptionQueue(
            content: content, transcriber: ScriptedTranscriber(["Clip.mp4": .success(.lines("Offline"))]),
            exchange: exchange
        )
        await queue.drain()
        let reads = await remote.lookups
        let writes = await remote.uploads
        XCTAssertTrue(reads.isEmpty && writes.isEmpty)

        await remote.connect(failNextUpload: true)
        do {
            try await exchange.upload(content, reconnect: true)
            XCTFail("Expected the first request to fail")
        } catch is URLError {}
        try await exchange.upload(content)
        try await exchange.upload(content)
        let uploads = await remote.uploads
        XCTAssertEqual(uploads.count, 1)
        XCTAssertEqual(uploads.first?.contentHash, Self.abcSHA256)
        XCTAssertEqual(uploads.first?.transcript?.segments.first?.text, "Offline")
    }

    func testDigestIncludesBytesAfterTheFirstChunkAndIgnoresFilenames() async throws {
        let prefix = String(repeating: "a", count: 1 << 20)
        let content = try await library([
            "A.mp4": prefix + "b", "Renamed.mp4": prefix + "b", "Different.mp4": prefix + "c",
        ])
        let remote = MediaServer()
        let exchange = CloudMediaExchange { remote }
        try await exchange.upload(content, reconnect: true)
        let hashes = await remote.uploads.map(\.contentHash)
        let first = "371264331be3a89bb42c4fea3770469e9094f6ce8c8244b9ac2beb9ffd80e621"
        let second = "be4c4bf5829b87611dc04ff389432174d632c85d564dd4a56284a9a782e54ccb"
        XCTAssertEqual(hashes.sorted(), [first, first, second])
    }
}

private actor MediaServer: CloudMediaSyncing {
    private(set) var isCloudEnabled: Bool
    private(set) var lookups = [String]()
    private(set) var uploads = [CloudMediaRecord]()
    private var failNextUpload = false
    private let hits: [String: CloudMediaTranscript]

    init(enabled: Bool = true, hits: [String: CloudMediaTranscript] = [:]) {
        self.isCloudEnabled = enabled
        self.hits = hits
    }

    func connect(failNextUpload: Bool) {
        isCloudEnabled = true
        self.failNextUpload = failNextUpload
    }

    func lookupTranscript(contentHash: String) -> CloudMediaTranscript? {
        lookups.append(contentHash)
        return hits[contentHash]
    }

    func uploadMedia(_ record: CloudMediaRecord) throws {
        if failNextUpload {
            failNextUpload = false
            throw URLError(.cannotConnectToHost)
        }
        uploads.append(record)
    }
}
