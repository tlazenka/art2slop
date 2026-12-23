import AVFoundation
import Combine
import XCTest
@testable import Art2SlopFeature

final class PlaybackPresentationTests: XCTestCase {
    @MainActor
    func testSearchStartsWithLeadInAndCaptionFollowsPlaybackAndCompletedSeeks() async throws {
        let fixture = PresentationTestFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        let match = TelevisionSaidMatch(document: .init(episode: episode), line: .init(
            url: episode.id, title: "", line: "Coffee, please.", startMilliseconds: 61_500,
            endMilliseconds: 63_000, matchingLines: 1,
            precedingLines: ["Good morning."], followingLines: ["With milk?"]
        ))

        fixture.manager.startPlayback(.episode(episode), from: match)
        await completePlaybackSeek(fixture.manager.playback, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [59.5])
        let player = fixture.manager.playback
        let request = fixture.manager.playbackRequest
        fixture.transport.emitDuration(200)
        await waitUntil { player.duration == 200 }

        // Advance between display ticks. Caption must read the player itself.
        fixture.transport.currentTime = CMTime(seconds: 84.125, preferredTimescale: 1_000)
        let first = try XCTUnwrap(player.pauseForCaption(of: .episode(episode)))
        XCTAssertEqual(first.url, episode.id)
        XCTAssertEqual(first.seconds, 84.125)
        XCTAssertEqual(first.timestamp, "1:24")
        XCTAssertTrue(player.isPaused)

        player.beginSeeking()
        player.updateSeeking(to: 0.2)
        XCTAssertNil(player.pauseForCaption(of: .episode(episode)))
        player.endSeeking()
        XCTAssertNil(player.pauseForCaption(of: .episode(episode)))
        await completePlaybackSeek(player, fixture.transport, at: 1, finished: true,
                                   resolvedTime: CMTime(seconds: 39.875, preferredTimescale: 1_000))
        let next = try XCTUnwrap(player.pauseForCaption(of: .episode(episode)))
        XCTAssertEqual(next.seconds, 39.875)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(first.seconds, 84.125)
        XCTAssertEqual(fixture.manager.playbackRequest, request)

        fixture.transport.emitEnd(for: try XCTUnwrap(fixture.transport.currentItem))
        await waitUntil { !fixture.manager.playHistory.isEmpty }
        XCTAssertNotEqual(fixture.manager.playbackRequest, request)
        await completeEpisodeReset(fixture.progress, at: 0)
    }

    @MainActor
    func testOnlyLocalVideoSearchSelectionsOfferAFrame() async throws {
        let fixture = PresentationTestFixture()
        defer { fixture.close() }
        var file = playbackTestMediaFile(1)
        let match = TelevisionSaidMatch(document: .init(file: file), line: .init(
            url: file.id, title: "", line: "Hello!", startMilliseconds: 500,
            endMilliseconds: 1_500, matchingLines: 1
        ))
        let manager = fixture.manager
        manager.startPlayback(.file(playbackTestMediaFile(2)), from: match)
        XCTAssertFalse(manager.isPlaybackPresented)
        manager.startPlayback(.file(file), from: match)
        await waitUntil { manager.playback.mediaState == .ready }
        let first = manager.playbackRequest
        let frame = try XCTUnwrap(manager.playback.pauseForCaption(of: .file(file)))
        XCTAssertEqual(frame.seconds, 0, "The lead-in is clamped to the beginning")
        manager.startPlayback(file)
        XCTAssertNotEqual(manager.playbackRequest, first)
        manager.startPlayback(.file(file), from: match)
        await waitUntil { manager.playback.mediaState == .ready }
        XCTAssertNotEqual(try XCTUnwrap(manager.playback.pauseForCaption(of: .file(file))).id, frame.id)
        manager.stopPlayback()
        XCTAssertNil(manager.playback.pauseForCaption(of: .file(file)))

        file.probe.hasVideo = false
        manager.startPlayback(.file(file), from: match)
        await waitUntil { manager.playback.mediaState == .ready }
        XCTAssertTrue(manager.isPlaybackPresented)
        XCTAssertTrue(fixture.transport.seeks.isEmpty, "Lead-in before zero starts at the beginning")
        XCTAssertNil(manager.playback.pauseForCaption(of: .file(file)), "A movie container can have only an audio track")
    }

    @MainActor
    func testPresentationStartsAfterPreparationAndSurvivesAutoplayAndRefresh() async throws {
        let fixture = PresentationTestFixture()
        defer { fixture.close() }
        let first = playbackTestEpisode(1)
        let second = playbackTestEpisode(2)
        var presentations: [Bool] = []
        let observation = fixture.manager.$isPlaybackPresented.sink { isPresented in
            presentations.append(isPresented)
            if isPresented {
                // @Published emits before assigning its own value. The episode
                // and player item must already exist when presentation begins.
                XCTAssertEqual(fixture.manager.playback.episode?.id, first.id)
                XCTAssertNotNil(fixture.transport.currentItem)
                guard case let .playingTelevisionEpisode(episode) = fixture.manager.videoState else {
                    return XCTFail("Presentation was published before its content was prepared")
                }
                XCTAssertEqual(episode.id, first.id)
            }
        }
        defer { observation.cancel() }

        fixture.manager.startPlayback(first)
        await completeSavedPosition(fixture.progress, at: 0, with: .success(nil))
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        let firstItem = try XCTUnwrap(fixture.transport.currentItem)
        XCTAssertEqual(presentations, [false, true])

        fixture.transport.emitEnd(for: firstItem)
        await waitUntil { fixture.progress.resetRequests.count == 1 }
        await waitUntil { if case .loading = fixture.manager.videoState { return true }; return false }
        guard case .loading = fixture.manager.videoState else {
            return XCTFail("Expected the next-episode lookup to show loading")
        }
        XCTAssertTrue(fixture.manager.isPlaybackPresented)
        await completeEpisodeReset(fixture.progress, at: 0)
        await completeEpisodeQuery(fixture.library, at: 0, with: .success([first, second]))
        await completeSavedPosition(fixture.progress, at: 1, with: .success(nil))
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        XCTAssertEqual(fixture.manager.playback.episode?.id, second.id)

        let secondItem = try XCTUnwrap(fixture.transport.currentItem)
        let refresh = fixture.manager.refreshTelevisionEpisodes()
        await completeEpisodeQuery(fixture.library, at: 1, with: .success([]))
        await refresh.value
        XCTAssertTrue(fixture.transport.currentItem === secondItem)
        XCTAssertEqual(presentations, [false, true], "Autoplay and refresh must keep one presentation session")

        fixture.manager.stopPlayback()
        XCTAssertEqual(presentations, [false, true, false])
        XCTAssertNil(fixture.transport.currentItem)
    }

}

@MainActor
private final class PresentationTestFixture {
    let defaults = PlaybackTestDefaults()
    let transport = TestPlaybackPlayer()
    let progress = TestPlaybackProgressStore()
    let library = TestEpisodePlaybackLibrary()
    let manager: AppManager

    init() {
        progress.holdsResets = true
        // No persistent store, document scan, network request or device audio.
        let dataManager = DataManager(fileManager: .default, container: makeTestLibraryContainer())
        let manager = AppManager(
            dataManager: dataManager,
            userDefaults: defaults.userDefaults,
            transport: transport,
            progressStore: progress,
            audioSession: TestPlaybackAudioSession(),
            episodeLibrary: library,
            metadataProvider: PresentationMetadataProvider(),
            importer: PresentationImporter()
        )
        self.manager = manager
    }

    func close() {
        manager.stopPlayback()
        transport.finishPendingWork()
        progress.finishPendingWork()
        library.finishPendingWork()
        defaults.close()
    }
}

@MainActor
private final class PresentationMetadataProvider: TelevisionMetadataProviding {
    func loadDetails(for episodes: [TelevisionEpisode]) async throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        ([], episodes)
    }
}

private actor PresentationImporter: TelevisionImporting {
    func importFiles(_ urls: [URL], progress: TelevisionImportProgress.Update) async -> TelevisionImportReport { TelevisionImportReport() }
    func processSharedFiles(progress: TelevisionImportProgress.Update) async -> TelevisionImportReport { TelevisionImportReport() }
}
