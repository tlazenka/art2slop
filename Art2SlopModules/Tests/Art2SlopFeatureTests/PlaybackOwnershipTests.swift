import AVFoundation
import UIKit
import XCTest
@testable import Art2SlopFeature

final class PlaybackOwnershipTests: XCTestCase {
    @MainActor
    func testItemReplacementReplayAndRebuiltViewsShareOnePlayer() async throws {
        let fixture = PlaybackTestFixture(volume: 0.2)
        defer { fixture.close() }
        let model = fixture.model
        let transport = fixture.transport
        let originalPlayer = model.player
        let renderedView = VideoPlayerUIView(player: originalPlayer, isApplicationActive: true)
        defer { renderedView.detach() }
        let firstEpisode = playbackTestEpisode(1)
        let secondEpisode = playbackTestEpisode(2)

        await startReadyPlayback(fixture, episode: firstEpisode)
        let firstItem = try XCTUnwrap(transport.currentItem)
        await startReadyPlayback(fixture, episode: secondEpisode)
        let secondItem = try XCTUnwrap(transport.currentItem)
        XCTAssertFalse(firstItem === secondItem)

        // Rebuild the view values around the same owner. The old implementation
        // allocated an unrelated AVPlayer when constructing a container value.
        let rebuiltContainer = VideoPlayerContainerView(model: model, onUserInteraction: {})
        let rebuiltControls = VideoPlayerControlsView(model: model, onUserInteraction: {})
        renderedView.setPlayer(rebuiltContainer.model.player)
        XCTAssertTrue(rebuiltControls.model.player === renderedView.player)
        XCTAssertTrue(renderedView.player === originalPlayer)
        XCTAssertTrue(renderedView.displayedPlayer === originalPlayer)

        // Replay of the same episode replaces its item explicitly, without
        // consulting a saved position or depending on a temporary loading view.
        await startReadyPlayback(fixture, episode: secondEpisode)
        let replayItem = try XCTUnwrap(transport.currentItem)
        XCTAssertFalse(secondItem === replayItem)
        XCTAssertTrue(model.player === originalPlayer)
        XCTAssertEqual(model.episode?.id, secondEpisode.id)
        await model.flushProgressWrites()
        XCTAssertEqual(fixture.store.selectedEpisodes.map(\.id), [firstEpisode.id, secondEpisode.id, secondEpisode.id])
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertEqual(transport.playVolumes, [Float(0.2), Float(0.2), Float(0.2)])
    }

    @MainActor
    func testSavedAndIntermediateVolumeChangesReachTheActiveTransportBeforePlay() async {
        let fixture = PlaybackTestFixture(volume: 0.23)
        defer { fixture.close() }
        XCTAssertEqual(fixture.transport.volume, Float(0.23))

        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        XCTAssertEqual(fixture.transport.playVolumes, [Float(0.23)])
        let originalPlayer = fixture.model.player

        // No editing-began/ended callback is needed to apply intermediate values.
        for value in [0.31, 0.44, 0.16, 0.0] {
            fixture.volumeSettings.setVolume(value)
            await waitUntil { fixture.transport.volume == Float(value) }
            XCTAssertEqual(fixture.transport.volume, Float(value))
            XCTAssertEqual(originalPlayer.volume, Float(value))
            XCTAssertEqual(fixture.defaults.userDefaults.double(forKey: "volumeSetting"), value)
        }

        await startReadyPlayback(fixture, episode: playbackTestEpisode(2))
        XCTAssertTrue(fixture.model.player === originalPlayer)
        XCTAssertEqual(fixture.transport.playVolumes.last, Float(0))
    }

    @MainActor
    func testStopClearsTheOwnedItemAndRejectsLateRestorationAndObservationCallbacks() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let transport = fixture.transport
        let events = PlaybackEventRecorder(model)

        model.load(playbackTestEpisode(1))
        await waitUntil { fixture.store.loadRequests.count == 1 }
        transport.emitDuration(120)
        await waitUntil { model.duration == 120 }
        transport.emitTime(30, every: PlaybackModel.displayInterval)
        XCTAssertEqual(model.duration, 120)
        XCTAssertEqual(model.positionFraction, 0, "Position updates wait for saved-position restoration")
        XCTAssertGreaterThan(transport.activeItemObservationCount, 0)
        let pausesBeforeStop = transport.pauseCount
        let cancellationsBeforeStop = transport.cancellationRequestCount

        model.stop()
        XCTAssertGreaterThan(transport.pauseCount, pausesBeforeStop)
        XCTAssertGreaterThan(transport.cancellationRequestCount, cancellationsBeforeStop)
        XCTAssertNil(transport.currentItem)
        XCTAssertNil(model.episode)
        XCTAssertTrue(model.isPaused)
        await waitUntil { transport.activeItemObservationCount == 0 }
        XCTAssertEqual(transport.activeItemObservationCount, 0)
        XCTAssertTrue(transport.itemObservationCancellationCounts.allSatisfy { $0 == 1 })

        await completeSavedPosition(fixture.store, at: 0, with: .success(45))
        transport.emitDuration(120, includingCancelled: true)
        transport.emitTime(120, every: PlaybackModel.displayInterval, includingCancelled: true)
        transport.emitTime(120, every: 5, includingCancelled: true)
        XCTAssertTrue(transport.seeks.isEmpty)
        XCTAssertTrue(transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
        XCTAssertEqual(events.endedEpisodes.count, 0)
        XCTAssertEqual(model.duration, 0)
        XCTAssertEqual(model.positionFraction, 0)

        model.stop()
        XCTAssertTrue(transport.itemObservationCancellationCounts.allSatisfy { $0 == 1 })
    }

    @MainActor
    func testAnOldPositionLookupCannotSeekOrStartTheReplacementItem() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let firstEpisode = playbackTestEpisode(1)
        let secondEpisode = playbackTestEpisode(2)
        fixture.model.load(firstEpisode)
        await waitUntil { fixture.store.loadRequests.count == 1 }
        fixture.model.load(secondEpisode)
        await waitUntil { fixture.store.loadRequests.count == 2 }
        let replacementItem = try XCTUnwrap(fixture.transport.currentItem)

        await completeSavedPosition(fixture.store, at: 0, with: .success(70))
        XCTAssertTrue(fixture.transport.seeks.isEmpty)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.transport.currentItem === replacementItem)
        XCTAssertEqual(fixture.model.episode?.id, secondEpisode.id)

        await completeSavedPosition(fixture.store, at: 1, with: .success(nil))
        await waitUntil { fixture.model.mediaState == .ready }
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
        XCTAssertTrue(fixture.transport.currentItem === replacementItem)
    }

    @MainActor
    func testAQueuedRestoreSeekCannotResumeAfterReplacementOrStop() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.model.load(playbackTestEpisode(1))
        await completeSavedPosition(fixture.store, at: 0, with: .success(70))
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [70])
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty, "Restoration must finish before starting playback")

        fixture.model.load(playbackTestEpisode(2))
        await completeSavedPosition(fixture.store, at: 1, with: .success(20))
        await waitUntil { fixture.transport.seeks.count == 2 }
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)

        fixture.model.stop()
        await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertNil(fixture.transport.currentItem)
    }

    @MainActor
    func testReplayIsIgnoredAfterDismissalAndStillWorksWhilePresented() async throws {
        let defaults = PlaybackTestDefaults(volume: 0.21)
        defer { defaults.close() }
        let transport = TestPlaybackPlayer()
        let store = TestPlaybackProgressStore()
        // The in-memory library is never read: all playback progress goes
        // through the injected fake, and this test never scans or autoplays.
        let dataManager = DataManager(fileManager: .default, container: makeTestLibraryContainer())
        let manager = AppManager(
            dataManager: dataManager,
            userDefaults: defaults.userDefaults,
            transport: transport,
            progressStore: store,
            audioSession: TestPlaybackAudioSession()
        )
        defer {
            manager.stopPlayback()
            transport.finishPendingWork()
            store.finishPendingWork()
        }
        let firstEpisode = playbackTestEpisode(1)
        let secondEpisode = playbackTestEpisode(2)

        manager.startPlayback(firstEpisode)
        await completeSavedPosition(store, at: 0, with: .success(nil))
        await waitUntil { manager.playback.mediaState == .ready }
        manager.playHistory = [.episode(firstEpisode)]
        manager.stopPlayback()
        let replacementsAfterStop = transport.replacedItems.count
        let playsAfterStop = transport.playVolumes.count
        manager.onReplayRequest()
        XCTAssertFalse(manager.isPlaybackPresented)
        XCTAssertEqual(transport.replacedItems.count, replacementsAfterStop)
        XCTAssertEqual(transport.playVolumes.count, playsAfterStop)
        XCTAssertNil(transport.currentItem)

        manager.startPlayback(secondEpisode)
        await completeSavedPosition(store, at: 1, with: .success(nil))
        await waitUntil { manager.playback.mediaState == .ready }
        manager.playHistory = [.episode(firstEpisode)]
        let lookupsBeforeReplay = store.loadRequests.count
        let playsBeforeReplay = transport.playVolumes.count
        manager.onReplayRequest()
        await waitUntil { manager.playback.mediaState == .ready }
        XCTAssertTrue(manager.isPlaybackPresented)
        XCTAssertNotNil(transport.currentItem)
        XCTAssertEqual(manager.playback.episode?.id, firstEpisode.id)
        XCTAssertEqual(manager.playback.positionFraction, 0)
        XCTAssertEqual(store.loadRequests.count, lookupsBeforeReplay, "Replay must begin without restoring an old position")
        XCTAssertEqual(transport.playVolumes.count, playsBeforeReplay + 1)
        XCTAssertEqual(transport.playVolumes.last, Float(0.21))
        guard case let .playingTelevisionEpisode(episode) = manager.videoState else {
            return XCTFail("Presented replay did not select its episode")
        }
        XCTAssertEqual(episode.id, firstEpisode.id)
    }
}
