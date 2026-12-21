import Foundation
import SwiftData
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

/// Probes use a temporary Documents folder, a temporary artwork folder and an
/// in-memory library. A table stands in for AVFoundation, except in the one
/// test that asks AVFoundation about a file that is not media.
final class TelevisionMediaProbeTests: XCTestCase {
    @MainActor
    func testANewFileIsPendingUntilItsProbeIsRecorded() async throws {
        let fixture = try ProbeFixture()
        defer { fixture.close() }
        try fixture.write("Show - S01E01.mp4")
        try fixture.write("Rain.m4a")
        fixture.prober.answer("Show - S01E01.mp4", .init(status: .playable, duration: 1312, hasVideo: true, artworkName: "show.jpg"))
        fixture.prober.answer("Rain.m4a", .init(status: .playable, duration: 60, hasVideo: false))

        let episodes = try await fixture.dataManager.getTelevisionEpisodes()
        let files = try await fixture.dataManager.getMediaFiles()
        XCTAssertEqual(episodes.map(\.probe.status), [.pending])
        XCTAssertEqual(files.map(\.probe.status), [.pending])

        let pass = try await fixture.probe()
        XCTAssertEqual(pass, TelevisionProbePass(recorded: true, isWaiting: false))
        XCTAssertEqual(fixture.prober.calls, ["Show - S01E01.mp4", "Rain.m4a"], "Episodes first, each once")

        let probedEpisodes = try await fixture.dataManager.getTelevisionEpisodes()
        let episode = try XCTUnwrap(probedEpisodes.first)
        XCTAssertEqual(episode.probe.status, .playable)
        XCTAssertEqual(episode.probe.duration, 1312)
        XCTAssertEqual(episode.probe.artworkUrl, fixture.artwork.appendingPathComponent("show.jpg"))
        let probedFiles = try await fixture.dataManager.getMediaFiles()
        let file = try XCTUnwrap(probedFiles.first)
        XCTAssertEqual(file.probe.duration, 60)
        XCTAssertTrue(PlaybackMedia.file(file).isAudio)

        let series = try await fixture.dataManager.getLibraryValues(playable: [episode.localUrl])
        XCTAssertEqual(series.first?.artworkUrl, episode.probe.artworkUrl, "A series shows its earliest episode's frame")
        XCTAssertEqual(series.first?.episodes.first?.lengthText(locale: Locale(identifier: "en_US")), "0:21:52")

        let again = try await fixture.probe()
        XCTAssertFalse(again.recorded)
        XCTAssertEqual(fixture.prober.calls.count, 2, "A recorded probe is not repeated")
    }

    @MainActor
    func testAChangedFileIsProbedAgainAndItsOldFrameRemoved() async throws {
        let fixture = try ProbeFixture()
        defer { fixture.close() }
        try fixture.write("Holiday.mov", "first cut")
        fixture.prober.answer("Holiday.mov", .init(status: .playable, duration: 30, hasVideo: true, artworkName: "first.jpg"))
        _ = try await fixture.dataManager.getMediaFiles()
        _ = try await fixture.probe()
        let firstFrame = fixture.artwork.appendingPathComponent("first.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstFrame.path))

        try fixture.write("Holiday.mov", "the longer second cut")
        let changed = try await fixture.dataManager.getMediaFiles()
        XCTAssertEqual(changed.map(\.probe.status), [.pending], "Another size means another probe")
        fixture.prober.answer("Holiday.mov", .init(status: .playable, duration: 45, hasVideo: true, artworkName: "second.jpg"))
        let pass = try await fixture.probe()
        XCTAssertTrue(pass.recorded)

        let files = try await fixture.dataManager.getMediaFiles()
        XCTAssertEqual(files.first?.probe.duration, 45)
        XCTAssertEqual(files.first?.probe.artworkUrl, fixture.artwork.appendingPathComponent("second.jpg"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstFrame.path), "The replaced frame is removed")
    }

    @MainActor
    func testArtworkMovesWithItsFolderAndAClearedFrameIsMadeAgain() async throws {
        let fixture = try ProbeFixture()
        defer { fixture.close() }
        try fixture.write("Show - S01E01.mp4")
        fixture.prober.answer("Show - S01E01.mp4", .init(status: .playable, duration: 1312, hasVideo: true, artworkName: "frame.jpg"))
        _ = try await fixture.dataManager.getTelevisionEpisodes()
        _ = try await fixture.probe()

        // iOS can move the app's folders between launches. The same frame in
        // the new Caches folder is found by its name.
        let moved = fixture.root.appendingPathComponent("MovedCaches", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixture.artwork.appendingPathComponent("frame.jpg"), to: moved.appendingPathComponent("frame.jpg")
        )
        let relaunched = DataManager(
            fileManager: .default, container: fixture.container, documentsDirectory: fixture.documents, artworkDirectory: moved
        )
        let found = try await relaunched.getTelevisionEpisodes()
        XCTAssertEqual(found.first?.probe.artworkUrl, moved.appendingPathComponent("frame.jpg"))
        XCTAssertEqual(found.first?.probe.status, .playable)

        // The system may clear Caches. The next scan probes the video again.
        try FileManager.default.removeItem(at: moved.appendingPathComponent("frame.jpg"))
        let cleared = try await relaunched.getTelevisionEpisodes()
        XCTAssertNil(cleared.first?.probe.artworkUrl)
        XCTAssertEqual(cleared.first?.probe.status, .pending)
    }

    @MainActor
    func testAFileStillBeingWrittenWaitsForALaterPass() async throws {
        let fixture = try ProbeFixture()
        defer { fixture.close() }
        try fixture.write("Rain.m4a")
        _ = try await fixture.dataManager.getMediaFiles()

        let pass = try await fixture.dataManager.probePendingMedia(using: fixture.prober, settleInterval: 60)
        XCTAssertEqual(pass, TelevisionProbePass(recorded: false, isWaiting: true))
        XCTAssertTrue(fixture.prober.calls.isEmpty, "A file modified moments ago is not opened")

        let later = try await fixture.dataManager.probePendingMedia(
            using: fixture.prober, settleInterval: 60, now: Date().addingTimeInterval(120)
        )
        XCTAssertTrue(later.recorded)
    }

    @MainActor
    func testAnUnsupportedFileIsNotProbedAgainUntilItChanges() async throws {
        let fixture = try ProbeFixture()
        defer { fixture.close() }
        try fixture.write("Notes - S01E01.mp4", "not a movie")
        _ = try await fixture.dataManager.getTelevisionEpisodes()
        _ = try await fixture.probe()

        let episodes = try await fixture.dataManager.getTelevisionEpisodes()
        XCTAssertEqual(episodes.map(\.probe.status), [.unsupported])
        _ = try await fixture.probe()
        XCTAssertEqual(fixture.prober.calls, ["Notes - S01E01.mp4"])
    }

    func testAVFoundationReportsAFileThatIsNotMediaAsUnsupported() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionMediaProbeTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Fake.mp4")
        try Data("not a movie".utf8).write(to: url)

        let result = await AVFoundationMediaProber(artworkDirectory: folder).probe(url)

        XCTAssertEqual(result.status, .unsupported)
        XCTAssertNil(result.artworkUrl)
        XCTAssertEqual(result.attributes.size, 11)
    }

    @MainActor
    func testARefreshListsTheLibraryAgainWhenProbesRecordSomething() async {
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let library = ImmediateEpisodeLibrary(episodes: [playbackTestEpisode(1)])
        let probing = ScriptedLibraryProbing(passes: [TelevisionProbePass(recorded: true), TelevisionProbePass()])
        let manager = AppManager(
            dataManager: DataManager(fileManager: .default, container: makeTestLibraryContainer()),
            userDefaults: defaults.userDefaults,
            transport: TestPlaybackPlayer(),
            progressStore: TestPlaybackProgressStore(),
            audioSession: TestPlaybackAudioSession(),
            episodeLibrary: library,
            metadataProvider: ImmediateMetadataProvider(),
            libraryProbing: probing
        )
        defer { manager.stopPlayback() }
        let revision = manager.listingRevision

        manager.refreshTelevisionEpisodes()
        await waitUntil { probing.calls == 2 }

        XCTAssertEqual(library.loads, 2, "What the probes recorded is listed")
        XCTAssertGreaterThan(manager.listingRevision, revision)
        XCTAssertNil(manager.libraryError)
    }

    @MainActor
    func testTheFolderWatcherReportsAFileAddedToTheFolder() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionFolderWatcherTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let changes = ChangeCounter()
        let watch = Task { @MainActor in
            for await _ in TelevisionFolderWatcher.changes(in: folder) { changes.count += 1 }
        }
        defer { watch.cancel() }

        // The source is armed once the stream starts; write until it reports.
        var written = 0
        let reported = await waitUntil {
            if changes.count == 0 && written < 100 {
                written += 1
                try? Data("clip".utf8).write(to: folder.appendingPathComponent("Clip \(written).mov"))
            }
            return changes.count > 0
        }
        XCTAssertTrue(reported)
    }
}

@MainActor
private final class ChangeCounter {
    var count = 0
}

/// Answers probes from a table of file names, writing each answer's frame into
/// the artwork folder as AVFoundationMediaProber would. Unknown files are
/// unsupported.
private final class TableMediaProber: TelevisionMediaProbing, @unchecked Sendable {
    struct Answer {
        var status: TelevisionProbeStatus
        var duration: TimeInterval?
        var hasVideo: Bool?
        var artworkName: String?
    }

    private let lock = NSLock()
    private let artworkDirectory: URL
    private var answers: [String: Answer] = [:]
    private var probed: [String] = []

    init(artworkDirectory: URL) {
        self.artworkDirectory = artworkDirectory
    }

    var calls: [String] { lock.withLock { probed } }

    func answer(_ filename: String, _ answer: Answer) {
        lock.withLock { answers[filename] = answer }
    }

    func probe(_ url: URL) async -> TelevisionProbeResult {
        let attributes = TelevisionFileAttributes(of: url)
        let answer: Answer? = lock.withLock {
            probed.append(url.lastPathComponent)
            return answers[url.lastPathComponent]
        }
        guard let answer else { return .unsupported(attributes) }
        var artworkUrl: URL?
        if let name = answer.artworkName {
            let frame = artworkDirectory.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
            try? Data("frame \(name)".utf8).write(to: frame)
            artworkUrl = frame
        }
        return TelevisionProbeResult(
            status: answer.status, duration: answer.duration, hasVideo: answer.hasVideo,
            artworkUrl: artworkUrl, attributes: attributes
        )
    }
}

@MainActor
private final class ProbeFixture {
    let root: URL
    let documents: URL
    let artwork: URL
    let container: ModelContainer
    let dataManager: DataManager
    let prober: TableMediaProber

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionMediaProbeTests-" + UUID().uuidString, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let artwork = root.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let container = try TelevisionLibraryStore.makeContainer(at: nil)
        self.root = root
        self.documents = documents
        self.artwork = artwork
        self.container = container
        self.dataManager = DataManager(
            fileManager: .default, container: container, documentsDirectory: documents, artworkDirectory: artwork
        )
        self.prober = TableMediaProber(artworkDirectory: artwork)
    }

    func write(_ filename: String, _ contents: String? = nil) throws {
        try Data((contents ?? "media fixture: \(filename)").utf8).write(to: documents.appendingPathComponent(filename))
    }

    /// One pass that does not wait for files to settle: fixtures write them just before.
    func probe() async throws -> TelevisionProbePass {
        try await dataManager.probePendingMedia(using: prober, settleInterval: 0)
    }

    func close() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Lists the same episodes at once, and counts the listings.
@MainActor
private final class ImmediateEpisodeLibrary: EpisodePlaybackLibrary {
    let episodes: [TelevisionEpisode]
    private(set) var loads = 0

    init(episodes: [TelevisionEpisode]) {
        self.episodes = episodes
    }

    func loadEpisodes() async throws -> [TelevisionEpisode] {
        loads += 1
        return episodes
    }
}

@MainActor
private final class ImmediateMetadataProvider: TelevisionMetadataProviding {
    func loadDetails(for episodes: [TelevisionEpisode]) async throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        ([], episodes)
    }
}

/// Returns the scripted passes in order, then empty ones.
@MainActor
private final class ScriptedLibraryProbing: TelevisionLibraryProbing {
    private var passes: [TelevisionProbePass]
    private(set) var calls = 0

    init(passes: [TelevisionProbePass]) {
        self.passes = passes
    }

    func probePendingMedia() async throws -> TelevisionProbePass {
        calls += 1
        return passes.isEmpty ? TelevisionProbePass() : passes.removeFirst()
    }
}
