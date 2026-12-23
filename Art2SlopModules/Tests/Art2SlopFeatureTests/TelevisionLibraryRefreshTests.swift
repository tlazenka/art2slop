import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

final class TelevisionLibraryRefreshTests: XCTestCase {
    @MainActor
    func testOlderListingCannotReplaceTheNewestSnapshotOrStartMetadataWork() async throws {
        let fixture = LibraryRefreshFixture()
        defer { fixture.close() }
        let old = playbackTestEpisode(1)
        let latest = playbackTestEpisode(2)

        let olderWork = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
        let latestWork = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 2 }) else { return }
        XCTAssertTrue(fixture.library.completeLoad(at: 1, with: .success([latest])))
        guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }
        XCTAssertEqual(try snapshot(fixture.manager).1.map(\.id), [latest.id])
        XCTAssertEqual(fixture.metadata.requests.first?.episodes.map(\.id), [latest.id])

        XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success([old])))
        await olderWork.value
        XCTAssertEqual(try snapshot(fixture.manager).1.map(\.id), [latest.id])
        XCTAssertEqual(fixture.metadata.requests.count, 1, "An obsolete listing must not start metadata enrichment")
        XCTAssertNil(fixture.manager.libraryError)
        XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([], []))))
        await latestWork.value
    }

    @MainActor
    func testRefreshPublishesPlainFilesAlongsideEpisodes() async throws {
        let fixture = LibraryRefreshFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        let files = (1...2).map(playbackTestMediaFile)
        fixture.library.mediaFiles = files

        let work = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
        XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success([episode])))
        guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }

        XCTAssertEqual(fixture.manager.mediaFiles.map(\.id), files.map(\.id))
        XCTAssertEqual(try snapshot(fixture.manager).1.map(\.id), [episode.id])
        XCTAssertEqual(fixture.metadata.requests.first?.episodes.map(\.id), [episode.id],
                       "Plain files never start series metadata lookups")
        XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([], []))))
        await work.value
        XCTAssertEqual(fixture.manager.mediaFiles.map(\.id), files.map(\.id))
        XCTAssertNil(fixture.manager.libraryError)
    }

    @MainActor
    func testOlderMetadataCannotReplaceANewerListingInEitherCompletionOrder() async throws {
        for oldDetailsArriveLast in [false, true] {
            let fixture = LibraryRefreshFixture()
            defer { fixture.close() }
            let old = playbackTestEpisode(1)
            let latest = playbackTestEpisode(2)
            let olderWork = fixture.manager.refreshTelevisionEpisodes()
            guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
            XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success([old])))
            guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }
            let latestWork = fixture.manager.refreshTelevisionEpisodes()
            guard await waitUntil({ fixture.library.loadRequests.count == 2 }) else { return }
            XCTAssertTrue(fixture.library.completeLoad(at: 1, with: .success([latest])))
            guard await waitUntil({ fixture.metadata.requests.count == 2 }) else { return }
            var oldDetails = old
            oldDetails.title = "Obsolete metadata"
            var latestDetails = latest
            latestDetails.title = "Current metadata"

            if !oldDetailsArriveLast {
                XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([], [oldDetails]))))
                await olderWork.value
                XCTAssertEqual(try snapshot(fixture.manager).1.map(\.id), [latest.id])
                XCTAssertNil(try snapshot(fixture.manager).1.first?.title)
            }
            XCTAssertTrue(fixture.metadata.complete(at: 1, with: .success(([], [latestDetails]))))
            await latestWork.value
            if oldDetailsArriveLast {
                XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([], [oldDetails]))))
                await olderWork.value
            }
            let displayed = try snapshot(fixture.manager).1
            XCTAssertEqual(displayed.map(\.id), [latest.id])
            XCTAssertEqual(displayed.first?.title, "Current metadata")
        }
    }

    @MainActor
    func testPartialMetadataPreservesEveryLocalFileAndItsIdentityAndProgress() async throws {
        let fixture = LibraryRefreshFixture()
        defer { fixture.close() }
        var first = playbackTestEpisode(1)
        first.timeWatched = 41
        var unrecognized = playbackTestEpisode(2)
        unrecognized.timeWatched = 87
        unrecognized.title = "Local title"
        let local = [first, unrecognized]
        let work = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
        XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success(local)))
        guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }

        var remote = TelevisionEpisode(
            seriesName: "Wrong remote identity", seasonNumber: 99, episodeNumber: 99,
            localUrl: first.localUrl, timeWatched: 0
        )
        remote.title = "Enriched title"
        remote.summary = "<p>Enriched summary</p>"
        let foreign = playbackTestEpisode(99)
        let series = TelevisionSeries(seriesName: first.seriesName, currentEpisode: nil)
        XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([series], [remote, foreign]))))
        await work.value

        let displayed = try snapshot(fixture.manager).1
        XCTAssertEqual(displayed.map(\.id), local.map(\.id), "Missing or unrelated metadata must not alter library membership or order")
        let enriched = try XCTUnwrap(displayed.first)
        XCTAssertEqual(enriched.localUrl, first.localUrl)
        XCTAssertEqual(enriched.seriesName, first.seriesName)
        XCTAssertEqual(enriched.seasonNumber, first.seasonNumber)
        XCTAssertEqual(enriched.episodeNumber, first.episodeNumber)
        XCTAssertEqual(enriched.timeWatched, 41)
        XCTAssertEqual(enriched.title, "Enriched title")
        XCTAssertEqual(enriched.summaryWithoutMarkup, "Enriched summary")
        let retained = try XCTUnwrap(displayed.last)
        XCTAssertEqual(retained.id, unrecognized.id)
        XCTAssertEqual(retained.timeWatched, 87)
        XCTAssertEqual(retained.title, "Local title")
    }

    @MainActor
    func testFailedMetadataKeepsTheLocalLibraryUsableOffline() async throws {
        let fixture = LibraryRefreshFixture()
        defer { fixture.close() }
        var episode = playbackTestEpisode(1)
        episode.timeWatched = 19
        episode.title = "Stored title"
        let work = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
        XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success([episode])))
        guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)

        XCTAssertTrue(fixture.metadata.complete(at: 0, with: .failure(failure)))
        await work.value

        let displayed = try XCTUnwrap(try snapshot(fixture.manager).1.first)
        XCTAssertEqual(displayed.id, episode.id)
        XCTAssertEqual(displayed.timeWatched, 19)
        XCTAssertEqual(displayed.title, "Stored title")
        XCTAssertNil(fixture.manager.libraryError, "Optional metadata failure must not turn a successful local listing into a library failure")
    }

    @MainActor
    func testFailedLocalRefreshRetainsThePreviousSnapshotAndRejectsOlderMetadata() async throws {
        let fixture = LibraryRefreshFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        let olderWork = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
        XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success([episode])))
        guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }
        let latestWork = fixture.manager.refreshTelevisionEpisodes()
        guard await waitUntil({ fixture.library.loadRequests.count == 2 }) else { return }
        let failure = NSError(domain: "LibraryRefreshTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The local library could not be read"])

        XCTAssertTrue(fixture.library.completeLoad(at: 1, with: .failure(failure)))
        await latestWork.value
        XCTAssertEqual(try snapshot(fixture.manager).1.map(\.id), [episode.id])
        XCTAssertEqual(fixture.manager.libraryError, failure.localizedDescription)
        var staleDetails = episode
        staleDetails.title = "Details from the superseded refresh"
        XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([], [staleDetails]))))
        await olderWork.value
        XCTAssertNil(try snapshot(fixture.manager).1.first?.title)
        XCTAssertEqual(fixture.manager.libraryError, failure.localizedDescription)
    }

    @MainActor
    func testImportTriggeredRefreshPreservesTheCurrentlyPlayingPlayerAndItem() async throws {
        let fixture = LibraryRefreshFixture()
        defer { fixture.close() }
        let playing = playbackTestEpisode(1)
        let added = playbackTestEpisode(2)
        fixture.manager.startPlayback(playing)
        guard await waitUntil({ fixture.progress.loadRequests.count == 1 }) else { return }
        XCTAssertTrue(fixture.progress.completeLoad(at: 0, with: .success(nil)))
        guard await waitUntil({ fixture.manager.playback.mediaState == .ready && !fixture.manager.playback.isPaused }) else { return }
        let player = fixture.manager.playback.player
        let item = try XCTUnwrap(fixture.transport.currentItem)
        let plays = fixture.transport.playVolumes.count
        let replacements = fixture.transport.replacedItems.count
        let activations = fixture.audioSession.activationCount

        let work = fixture.manager.imports.importFiles([added.localUrl])
        await work.value
        guard await waitUntil({ fixture.library.loadRequests.count == 1 }) else { return }
        XCTAssertTrue(fixture.library.completeLoad(at: 0, with: .success([playing, added])))
        guard await waitUntil({ fixture.metadata.requests.count == 1 }) else { return }
        var enriched = playing
        enriched.title = "Newly loaded metadata"
        XCTAssertTrue(fixture.metadata.complete(at: 0, with: .success(([], [enriched]))))
        guard await waitUntil({
            guard case let .televisionEpisodeSelection((_, episodes)) = fixture.manager.appState else { return false }
            return episodes.first?.title == "Newly loaded metadata"
        }) else { return }

        XCTAssertEqual(try snapshot(fixture.manager).1.map(\.id), [playing.id, added.id])
        XCTAssertTrue(fixture.manager.playback.player === player)
        XCTAssertTrue(fixture.transport.currentItem === item)
        XCTAssertEqual(fixture.transport.playVolumes.count, plays)
        XCTAssertEqual(fixture.transport.replacedItems.count, replacements)
        XCTAssertEqual(fixture.audioSession.activationCount, activations)
        XCTAssertTrue(fixture.manager.isPlaybackPresented)
        XCTAssertFalse(fixture.manager.playback.isPaused)
        XCTAssertEqual(fixture.manager.playback.episode?.id, playing.id)
        guard case let .playingTelevisionEpisode(selected) = fixture.manager.videoState else {
            return XCTFail("A library refresh changed the playback presentation")
        }
        XCTAssertEqual(selected.id, playing.id)
    }

    @MainActor
    private func snapshot(_ manager: AppManager, file: StaticString = #filePath, line: UInt = #line) throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        let value: ([TelevisionSeries], [TelevisionEpisode])?
        if case let .televisionEpisodeSelection(snapshot) = manager.appState {
            value = snapshot
        } else {
            value = nil
        }
        return try XCTUnwrap(value, "Expected a usable local library", file: file, line: line)
    }
}

@MainActor
private final class RefreshMetadataProvider: TelevisionMetadataProviding {
    struct Request {
        let episodes: [TelevisionEpisode]
        var completion: CheckedContinuation<([TelevisionSeries], [TelevisionEpisode]), Error>?
    }
    private(set) var requests: [Request] = []
    private var isFinishing = false

    func loadDetails(for episodes: [TelevisionEpisode]) async throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        guard !isFinishing else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
            requests.append(Request(episodes: episodes, completion: continuation))
        }
    }

    @discardableResult
    func complete(at index: Int, with result: Result<([TelevisionSeries], [TelevisionEpisode]), Error>) -> Bool {
        guard requests.indices.contains(index), let completion = requests[index].completion else { return false }
        requests[index].completion = nil
        completion.resume(with: result)
        return true
    }

    func finishPendingWork() {
        isFinishing = true
        for index in requests.indices { _ = complete(at: index, with: .failure(CancellationError())) }
    }
}

private actor SuccessfulRefreshImporter: TelevisionImporting {
    func importFiles(_ urls: [URL], progress: TelevisionImportProgress.Update) async -> TelevisionImportReport {
        TelevisionImportReport(imported: urls.map(\.lastPathComponent))
    }

    func processSharedFiles(progress: TelevisionImportProgress.Update) async -> TelevisionImportReport { TelevisionImportReport() }
}

@MainActor
private final class LibraryRefreshFixture {
    let defaults = PlaybackTestDefaults(volume: 0.27)
    let transport = TestPlaybackPlayer()
    let progress = TestPlaybackProgressStore()
    let library = TestEpisodePlaybackLibrary()
    let audioSession = TestPlaybackAudioSession()
    let metadata = RefreshMetadataProvider()
    let manager: AppManager

    init() {
        // All listing, metadata, import and playback operations are injected.
        // This empty in-memory library is never read; no application files are.
        let dataManager = DataManager(fileManager: .default, container: makeTestLibraryContainer())
        manager = AppManager(
            dataManager: dataManager,
            userDefaults: defaults.userDefaults,
            transport: transport,
            progressStore: progress,
            audioSession: audioSession,
            episodeLibrary: library,
            metadataProvider: metadata,
            importer: SuccessfulRefreshImporter()
        )
    }

    func close() {
        manager.stopPlayback()
        transport.finishPendingWork()
        progress.finishPendingWork()
        library.finishPendingWork()
        metadata.finishPendingWork()
        defaults.close()
    }
}
