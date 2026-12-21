import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackReadinessTests: XCTestCase {
    @MainActor
    func testRestorationWaitsForBothReadinessAndSavedPositionInEitherOrder() async throws {
        for readinessArrivesFirst in [false, true] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            fixture.transport.initialItemStatus = .unknown
            fixture.model.load(playbackTestEpisode(1))
            let item = try XCTUnwrap(fixture.transport.currentItem)
            XCTAssertEqual(fixture.model.mediaState, .preparing)

            if readinessArrivesFirst {
                let samples = fixture.transport.itemStatusReadCount
                fixture.transport.emitItemStatus(.readyToPlay, for: item)
                await waitUntil { fixture.transport.itemStatusReadCount > samples }
            } else {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
            }
            XCTAssertTrue(fixture.transport.seeks.isEmpty)
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            XCTAssertEqual(fixture.model.mediaState, .preparing)

            if readinessArrivesFirst {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
            } else {
                fixture.transport.emitItemStatus(.readyToPlay, for: item)
            }
            await waitUntil { fixture.transport.seeks.count == 1 }
            XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [80])
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty, "The saved-position seek must finish before playback")

            let preparingSamples = fixture.transport.itemStatusReadCount
            fixture.transport.emitItemStatus(.readyToPlay, for: item)
            await waitUntil { fixture.transport.itemStatusReadCount > preparingSamples }
            XCTAssertEqual(fixture.transport.seeks.count, 1, "Repeated readiness must not submit another restore seek")
            await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
            XCTAssertEqual(fixture.model.mediaState, .ready)
            XCTAssertEqual(fixture.transport.playVolumes.count, 1)
            XCTAssertFalse(fixture.model.isPaused)

            let readySamples = fixture.transport.itemStatusReadCount
            fixture.transport.emitItemStatus(.readyToPlay, for: item)
            await waitUntil { fixture.transport.itemStatusReadCount > readySamples }
            XCTAssertEqual(fixture.transport.playVolumes.count, 1, "Readiness is not another user Play command")
        }
    }

    @MainActor
    func testAnEpisodeWithoutSavedProgressStillWaitsForReadiness() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.transport.initialItemStatus = .unknown
        fixture.model.load(playbackTestEpisode(1))
        let item = try XCTUnwrap(fixture.transport.currentItem)

        await completeSavedPosition(fixture.store, at: 0, with: .success(nil))
        XCTAssertEqual(fixture.model.mediaState, .preparing)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.transport.seeks.isEmpty)

        fixture.transport.emitItemStatus(.readyToPlay, for: item)
        await waitUntil { fixture.model.mediaState == .ready }
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
        XCTAssertTrue(fixture.transport.seeks.isEmpty)
    }

    @MainActor
    func testStartingAtALineSeeksThereWithoutLookingUpTheSavedPosition() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.transport.initialItemStatus = .unknown
        fixture.model.load(.episode(playbackTestEpisode(1)), startingAt: 59.5)
        let item = try XCTUnwrap(fixture.transport.currentItem)

        fixture.transport.emitItemStatus(.readyToPlay, for: item)
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [59.5])
        XCTAssertTrue(fixture.store.loadRequests.isEmpty, "Where it was left does not matter")
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty, "The seek finishes before playback")
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
    }

    @MainActor
    func testStartingAtTheBeginningNeedsNoSeek() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.transport.initialItemStatus = .unknown
        fixture.model.load(.episode(playbackTestEpisode(1)), startingAt: -1)
        let item = try XCTUnwrap(fixture.transport.currentItem)

        fixture.transport.emitItemStatus(.readyToPlay, for: item)
        await waitUntil { fixture.model.mediaState == .ready }
        XCTAssertTrue(fixture.transport.seeks.isEmpty)
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
    }

    @MainActor
    func testItemFailureDuringPreparationRejectsLateRestoreAndReadyCallbacks() async throws {
        for positionArrivesBeforeFailure in [false, true] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            fixture.transport.initialItemStatus = .unknown
            let events = PlaybackEventRecorder(fixture.model)
            let episode = playbackTestEpisode(1)
            fixture.model.load(episode)
            let item = try XCTUnwrap(fixture.transport.currentItem)
            await waitUntil { fixture.store.loadRequests.count == 1 }
            if positionArrivesBeforeFailure {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
            }

            fixture.transport.emitItemStatus(.failed, for: item, error: mediaFailure())
            await assertMediaFailure(fixture.model)
            XCTAssertEqual(fixture.model.episode?.id, episode.id, "Keep the selection available for explicit retry")
            XCTAssertNil(fixture.transport.currentItem)
            await waitUntil { fixture.transport.activeItemObservationCount == 0 }
            XCTAssertEqual(fixture.transport.activeItemObservationCount, 0)

            if !positionArrivesBeforeFailure {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
            }
            fixture.transport.emitItemStatus(.readyToPlay, for: item, includingCancelled: true)
            fixture.transport.emitEnd(for: item, includingCancelled: true)
            await assertMediaFailure(fixture.model)
            XCTAssertTrue(fixture.transport.seeks.isEmpty)
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            XCTAssertEqual(events.endedEpisodes.count, 0)
        }
    }

    @MainActor
    func testAsynchronousInitialStatusFailureStopsPreparationAndCancelsEveryObservation() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.transport.initialItemStatus = .failed
        fixture.transport.initialItemError = mediaFailure()

        // Subscription is synchronous; the buffered initial failure is handled
        // asynchronously after association. It must still stop preparation.
        fixture.model.load(playbackTestEpisode(1))

        await assertMediaFailure(fixture.model)
        XCTAssertNil(fixture.transport.currentItem)
        XCTAssertEqual(fixture.model.episode?.id, playbackTestEpisode(1).id)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        await waitUntil { fixture.transport.activeItemObservationCount == 0 }
        XCTAssertEqual(fixture.transport.activeItemObservationCount, 0)
        XCTAssertTrue(fixture.transport.itemObservationCancellationCounts.allSatisfy { $0 == 1 })
    }

    @MainActor
    func testNativeItemFailureDuringPlaybackDoesNotCountAsSuccessfulCompletion() async throws {
        for usingFailureNotification in [false, true] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            let events = PlaybackEventRecorder(fixture.model)
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            let item = try XCTUnwrap(fixture.transport.currentItem)
            XCTAssertEqual(fixture.model.mediaState, .ready)
            XCTAssertEqual(fixture.transport.playVolumes.count, 1)

            if usingFailureNotification {
                fixture.transport.emitFailureToEnd(for: item, error: mediaFailure())
            } else {
                fixture.transport.emitItemStatus(.failed, for: item, error: mediaFailure())
            }
            await assertMediaFailure(fixture.model)
            await waitUntil { fixture.transport.activeItemObservationCount == 0 }
            fixture.transport.emitEnd(for: item, includingCancelled: true)

            await assertMediaFailure(fixture.model)
            XCTAssertTrue(fixture.model.isPaused)
            XCTAssertNil(fixture.transport.currentItem)
            XCTAssertEqual(fixture.transport.playVolumes.count, 1)
            XCTAssertEqual(events.endedEpisodes.count, 0, "A decoding/read failure must not advance or reset completed-episode progress")
        }
    }

    @MainActor
    func testReplacedItemFailuresCannotPoisonTheNewSelection() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        let previousItem = try XCTUnwrap(fixture.transport.currentItem)
        let selected = playbackTestEpisode(2)
        await startReadyPlayback(fixture, episode: selected)
        let currentItem = try XCTUnwrap(fixture.transport.currentItem)
        let plays = fixture.transport.playVolumes.count
        await waitUntil {
            fixture.transport.itemStatusObservations.filter { $0.item === previousItem }.allSatisfy { $0.state.isCancelled }
                && fixture.transport.failureToEndObservations.filter { $0.item === previousItem }.allSatisfy { $0.state.isCancelled }
        }

        fixture.transport.emitItemStatus(.failed, for: previousItem, error: mediaFailure(), includingCancelled: true)
        fixture.transport.emitFailureToEnd(for: previousItem, error: mediaFailure(), includingCancelled: true)

        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertEqual(fixture.model.episode?.id, selected.id)
        XCTAssertTrue(fixture.transport.currentItem === currentItem)
        XCTAssertFalse(fixture.model.isPaused)
        XCTAssertEqual(fixture.transport.playVolumes.count, plays)
    }

    @MainActor
    func testTerminalPlayerFailureRebuildsOnRetryAndRejectsOldPlayerEvents() async throws {
        let fixture = PlaybackTestFixture(volume: 0.27)
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        fixture.model.load(episode)
        let previousPlayer = fixture.model.player
        let previousItem = try XCTUnwrap(fixture.transport.currentItem)
        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertEqual(fixture.transport.seeks.count, 1)

        fixture.transport.emitPlayerStatus(.failed, error: mediaFailure())
        await assertMediaFailure(fixture.model)
        XCTAssertTrue(fixture.transport.seeks[0].cancellationRequested)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)

        fixture.model.retryPlayback()
        XCTAssertEqual(fixture.transport.rebuildCount, 1)
        XCTAssertFalse(fixture.model.player === previousPlayer)
        XCTAssertTrue(fixture.model.player === fixture.transport.player)
        XCTAssertEqual(fixture.model.episode?.id, episode.id)
        XCTAssertEqual(fixture.model.mediaState, .preparing)
        await waitUntil {
            fixture.transport.playerStatusObservations.filter { $0.player === previousPlayer }.allSatisfy { $0.state.isCancelled }
        }
        XCTAssertTrue(fixture.transport.playerStatusObservations
            .filter { $0.player === previousPlayer }
            .allSatisfy { $0.state.isCancelled })

        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty, "An obsolete restoration must not start the replacement player")
        await completeSavedPosition(fixture.store, at: 1, with: .success(80))
        await waitUntil { fixture.transport.seeks.count == 2 }
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [80, 80])
        await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
        let recoveredItem = try XCTUnwrap(fixture.transport.currentItem)

        fixture.transport.emitPlayerStatus(.failed, error: mediaFailure(), for: previousPlayer, includingCancelled: true)
        fixture.transport.emitFailureToEnd(for: previousItem, error: mediaFailure(), includingCancelled: true)
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertTrue(fixture.transport.currentItem === recoveredItem)
        XCTAssertEqual(fixture.transport.playVolumes, [Float(0.27)])
        XCTAssertEqual(fixture.model.player.volume, Float(0.27), "Recovery must reapply volume to the new native object")
    }

    @MainActor
    func testUnfinishedCurrentRestorationIsActionableAndExplicitRetryRestoresAgain() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.model.load(playbackTestEpisode(1))
        let originalItem = try XCTUnwrap(fixture.transport.currentItem)
        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)

        XCTAssertEqual(fixture.model.mediaState, .ready, "An interrupted seek is distinct from failed media")
        XCTAssertNotNil(fixture.model.seekError)
        XCTAssertTrue(fixture.transport.currentItem === originalItem)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)

        fixture.model.retryPlayback()
        XCTAssertNil(fixture.model.seekError)
        XCTAssertFalse(fixture.transport.currentItem === originalItem)
        XCTAssertEqual(fixture.transport.rebuildCount, 0, "A seek retry does not require replacing a healthy player")
        await completeSavedPosition(fixture.store, at: 1, with: .success(80))
        await waitUntil { fixture.transport.seeks.count == 2 }
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [80, 80])
        await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
    }

    @MainActor
    func testPauseStopAndReplacementInvalidatePreparationThatIsStillWaitingForReadiness() async throws {
        for action in PreparationCancellation.allCases {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            fixture.transport.initialItemStatus = .unknown
            fixture.model.load(playbackTestEpisode(1))
            let previousItem = try XCTUnwrap(fixture.transport.currentItem)
            await waitUntil { fixture.store.loadRequests.count == 1 }

            switch action {
            case .pause: fixture.model.pause()
            case .stop: fixture.model.stop()
            case .replace:
                fixture.transport.initialItemStatus = .readyToPlay
                await startReadyPlayback(fixture, episode: playbackTestEpisode(2))
            }
            let plays = fixture.transport.playVolumes.count
            await completeSavedPosition(fixture.store, at: 0, with: .success(80))
            fixture.transport.emitItemStatus(.readyToPlay, for: previousItem, includingCancelled: true)
            XCTAssertTrue(fixture.transport.seeks.isEmpty)
            XCTAssertEqual(fixture.transport.playVolumes.count, plays)

            switch action {
            case .pause:
                await waitUntil { fixture.model.mediaState == .ready }
                XCTAssertEqual(fixture.model.mediaState, .ready)
                XCTAssertTrue(fixture.model.isPaused)
                fixture.model.play()
                XCTAssertEqual(fixture.transport.playVolumes.count, plays + 1)
            case .stop:
                XCTAssertEqual(fixture.model.mediaState, .idle)
                XCTAssertNil(fixture.model.episode)
                XCTAssertNil(fixture.transport.currentItem)
            case .replace:
                XCTAssertEqual(fixture.model.mediaState, .ready)
                XCTAssertEqual(fixture.model.episode?.id, playbackTestEpisode(2).id)
                XCTAssertFalse(fixture.model.isPaused)
            }
        }
    }

    @MainActor
    private func assertMediaFailure(_ model: PlaybackModel, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil(file: file, line: line) { model.mediaError != nil }
        guard case let .failed(message) = model.mediaState else {
            return XCTFail("Expected an actionable native media failure", file: file, line: line)
        }
        XCTAssertFalse(message.isEmpty, file: file, line: line)
    }

    private func mediaFailure() -> Error {
        NSError(domain: "PlaybackReadinessTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The movie could not be decoded"])
    }

    private enum PreparationCancellation: CaseIterable {
        case pause, stop, replace
    }
}
