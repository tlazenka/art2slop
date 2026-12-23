import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackMediaServicesResetTests: XCTestCase {
    @MainActor
    func testResetWhilePlayingPausedOrSeekingRequiresExplicitRetryAtTheLastResolvedTime() async throws {
        for phase in PlaybackPhase.allCases {
            let fixture = PlaybackTestFixture(volume: 0.23)
            defer { fixture.close() }
            let episode = playbackTestEpisode(1)
            await startReadyPlayback(fixture, episode: episode)
            let previousPlayer = fixture.model.player
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            fixture.transport.emitTime(42.5, every: PlaybackModel.displayInterval)
            await waitUntil { fixture.model.positionFraction == 42.5 / 200 }
            var expectedPosition = 42.5

            switch phase {
            case .playing:
                break
            case .paused:
                fixture.transport.currentTime = mediaTime(43.75)
                fixture.model.pause()
                expectedPosition = 43.75
            case .pendingSeek, .completedSeek:
                fixture.model.beginSeeking()
                fixture.model.positionFraction = 0.8
                await submitPlaybackSeek(fixture.model, fixture.transport)
                if phase == .completedSeek {
                    await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true, resolvedTime: mediaTime(159.75))
                    expectedPosition = 159.75
                }
            }
            let playsBeforeReset = fixture.transport.playVolumes.count
            let activationsBeforeReset = fixture.audioSession.activationCount
            let lookupsBeforeReset = fixture.store.loadRequests.count

            // The old native object need not expose a usable timeline after
            // media services fail. Recovery must retain the last known value.
            fixture.transport.currentTime = .invalid
            await resetMediaServices(fixture.transport)

            await assertRecoveryNeeded(fixture.model)
            XCTAssertFalse(fixture.model.player === previousPlayer)
            XCTAssertTrue(fixture.model.player === fixture.transport.player)
            XCTAssertEqual(fixture.transport.rebuildCount, 1)
            XCTAssertEqual(fixture.model.player.volume, Float(0.23))
            XCTAssertEqual(fixture.model.episode?.id, episode.id)
            XCTAssertNil(fixture.transport.currentItem)
            XCTAssertFalse(fixture.model.isSeeking)
            await waitUntil { fixture.transport.activeItemObservationCount == 0 }
            XCTAssertEqual(fixture.transport.activeItemObservationCount, 0)
            XCTAssertEqual(fixture.audioSession.configurationResetCount, 1)
            XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset)

            if phase == .pendingSeek {
                XCTAssertTrue(fixture.transport.seeks[0].cancellationRequested)
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
                XCTAssertEqual(fixture.transport.currentTime.seconds, 0)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset)
                await assertRecoveryNeeded(fixture.model)
            }

            let recoverySeek = fixture.transport.seeks.count
            fixture.model.retryPlayback()
            await waitUntil { fixture.transport.seeks.count == recoverySeek + 1 }
            XCTAssertEqual(fixture.store.loadRequests.count, lookupsBeforeReset,
                           "A resolved cached time must not be replaced by an older persistence lookup")
            XCTAssertEqual(fixture.transport.seeks.count, recoverySeek + 1)
            XCTAssertEqual(fixture.transport.seeks.last?.time.seconds, expectedPosition)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset)
            XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset)
            await completePlaybackSeek(fixture.model, fixture.transport, at: recoverySeek, finished: true)
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }

            XCTAssertEqual(fixture.model.mediaState, .ready)
            XCTAssertEqual(fixture.transport.currentTime.seconds, expectedPosition)
            XCTAssertEqual(fixture.model.positionFraction, expectedPosition / 200, accuracy: 0.000_001)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset + 1)
            XCTAssertEqual(fixture.transport.playVolumes.last, Float(0.23))
            XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset + 1)
            XCTAssertFalse(fixture.model.isPaused)
        }
    }

    @MainActor
    func testResetDuringUnresolvedPreparationRepeatsTheLookupAndRejectsOldCallbacks() async throws {
        for phase in PreparationPhase.allCases {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            if phase == .unknown { fixture.transport.initialItemStatus = .unknown }
            let episode = playbackTestEpisode(1)
            let events = PlaybackEventRecorder(fixture.model)
            fixture.model.load(episode)
            let previousItem = try XCTUnwrap(fixture.transport.currentItem)
            await waitUntil { fixture.store.loadRequests.count == 1 }
            if phase != .lookup {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                if phase != .unknown { await waitUntil { fixture.transport.seeks.count == 1 } }
                if phase == .unfinishedSeek {
                    await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)
                }
            }

            await resetMediaServices(fixture.transport)
            await assertRecoveryNeeded(fixture.model)
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            XCTAssertEqual(fixture.audioSession.activationCount, 0)
            XCTAssertEqual(fixture.store.loadRequests.count, 1, "Reset alone must not restart preparation")
            XCTAssertTrue(fixture.store.savedPositions.isEmpty)

            if phase == .lookup {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
            } else if phase == .pendingSeek {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
            }
            fixture.transport.emitItemStatus(.readyToPlay, for: previousItem, includingCancelled: true)
            fixture.transport.emitFailureToEnd(for: previousItem, error: resetFailure(), includingCancelled: true)
            fixture.transport.emitEnd(for: previousItem, includingCancelled: true)
            await assertRecoveryNeeded(fixture.model)
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            XCTAssertEqual(events.endedEpisodes.count, 0)

            fixture.transport.initialItemStatus = .readyToPlay
            fixture.model.retryPlayback()
            let replacementItem = try XCTUnwrap(fixture.transport.currentItem)
            XCTAssertFalse(replacementItem === previousItem)
            await waitUntil { fixture.store.loadRequests.count == 2 }
            XCTAssertEqual(fixture.store.loadRequests.count, 2)
            XCTAssertEqual(fixture.store.loadRequests.last?.episode.id, episode.id)
            XCTAssertEqual(fixture.model.mediaState, .preparing)
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            fixture.transport.emitItemStatus(.failed, for: previousItem, error: resetFailure(), includingCancelled: true)
            XCTAssertEqual(fixture.model.mediaState, .preparing)

            let recoverySeek = fixture.transport.seeks.count
            await completeSavedPosition(fixture.store, at: 1, with: .success(80))
            await waitUntil { fixture.transport.seeks.count == recoverySeek + 1 }
            XCTAssertEqual(fixture.transport.seeks.last?.time.seconds, 80)
            await completePlaybackSeek(fixture.model, fixture.transport, at: recoverySeek, finished: true)
            XCTAssertEqual(fixture.model.mediaState, .ready)
            XCTAssertEqual(fixture.transport.currentTime.seconds, 80)
            XCTAssertEqual(fixture.transport.playVolumes.count, 1)
            XCTAssertEqual(events.endedEpisodes.count, 0)
        }
    }

    @MainActor
    func testRepeatedResetsKeepOneSessionObservationAndPreserveRecoveryPosition() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.transport.emitTime(34.5, every: PlaybackModel.displayInterval)
        await waitUntil { fixture.model.positionFraction == 34.5 / 200 }
        let initialActivations = fixture.audioSession.activationCount
        let initialPlays = fixture.transport.playVolumes.count

        for expectedRebuilds in 1...3 {
            let previousPlayer = fixture.model.player
            await resetMediaServices(fixture.transport)
            await assertRecoveryNeeded(fixture.model)
            XCTAssertFalse(fixture.model.player === previousPlayer)
            XCTAssertEqual(fixture.transport.rebuildCount, expectedRebuilds)
            XCTAssertEqual(fixture.audioSession.configurationResetCount, expectedRebuilds)
            XCTAssertEqual(fixture.transport.mediaServicesResetObservations.count, 1)
            XCTAssertEqual(fixture.transport.mediaServicesResetObservations.first?.state.cancellationCount, 0)
            XCTAssertEqual(fixture.audioSession.activationCount, initialActivations)
            XCTAssertEqual(fixture.transport.playVolumes.count, initialPlays)
        }

        fixture.model.retryPlayback()
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertEqual(fixture.transport.seeks.last?.time.seconds, 34.5)

        // A second reset may interrupt explicit recovery before a native seek
        // has resolved. The preserved recovery point must survive that window.
        await resetMediaServices(fixture.transport)
        await assertRecoveryNeeded(fixture.model)
        XCTAssertEqual(fixture.transport.rebuildCount, 4)
        XCTAssertTrue(fixture.transport.seeks[0].cancellationRequested)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, initialPlays)
        fixture.model.retryPlayback()
        await waitUntil { fixture.transport.seeks.count == 2 }
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [34.5, 34.5])
        await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertEqual(fixture.transport.playVolumes.count, initialPlays + 1)

        await resetMediaServices(fixture.transport)
        await assertRecoveryNeeded(fixture.model)
        XCTAssertEqual(fixture.transport.rebuildCount, 5)
        XCTAssertEqual(fixture.audioSession.configurationResetCount, 5)
        XCTAssertEqual(fixture.transport.mediaServicesResetObservations.count, 1)
        XCTAssertEqual(fixture.transport.mediaServicesResetObservations.first?.state.cancellationCount, 0)
        XCTAssertEqual(fixture.transport.playVolumes.count, initialPlays + 1)
    }

    @MainActor
    func testResetRecoversATerminalPlayerAndRejectsThatPlayersLateEvents() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        await startReadyPlayback(fixture, episode: episode)
        let previousPlayer = fixture.model.player
        let previousItem = try XCTUnwrap(fixture.transport.currentItem)
        let previousStatus = try XCTUnwrap(fixture.transport.statusObservations.last)
        let previousTime = try XCTUnwrap(fixture.transport.timeObservations.first { $0.interval == 5 })
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.transport.emitTime(57.25, every: PlaybackModel.displayInterval)
        await waitUntil { fixture.model.positionFraction == 57.25 / 200 }
        fixture.transport.emitPlayerStatus(.failed, error: resetFailure())
        await assertRecoveryNeeded(fixture.model)
        let activationsBeforeReset = fixture.audioSession.activationCount

        await resetMediaServices(fixture.transport)
        XCTAssertEqual(fixture.transport.rebuildCount, 1)
        XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset)
        XCTAssertFalse(fixture.model.player === previousPlayer)
        fixture.model.retryPlayback()
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertEqual(fixture.transport.seeks.last?.time.seconds, 57.25)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        let recoveredPlayer = fixture.model.player
        let recoveredItem = try XCTUnwrap(fixture.transport.currentItem)
        let playsAfterRecovery = fixture.transport.playVolumes.count
        let writesAfterRecovery = fixture.store.savedPositions.count

        previousStatus.handler(.paused)
        previousTime.handler(199)
        fixture.transport.emitPlayerStatus(.failed, error: resetFailure(), for: previousPlayer, includingCancelled: true)
        fixture.transport.emitItemStatus(.failed, for: previousItem, error: resetFailure(), includingCancelled: true)
        fixture.transport.emitFailureToEnd(for: previousItem, error: resetFailure(), includingCancelled: true)
        fixture.transport.emitEnd(for: previousItem, includingCancelled: true)

        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertFalse(fixture.model.isPaused)
        XCTAssertTrue(fixture.model.player === recoveredPlayer)
        XCTAssertTrue(fixture.transport.currentItem === recoveredItem)
        XCTAssertEqual(fixture.model.episode?.id, episode.id)
        XCTAssertEqual(fixture.transport.rebuildCount, 1)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsAfterRecovery)
        XCTAssertEqual(fixture.store.savedPositions.count, writesAfterRecovery)
        XCTAssertEqual(fixture.transport.currentTime.seconds, 57.25)
    }

    @MainActor
    func testConfigurationResetFailureIsVisibleWithoutAutostartAndCanBeRetried() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.transport.emitTime(31.5, every: PlaybackModel.displayInterval)
        await waitUntil { fixture.model.positionFraction == 31.5 / 200 }
        fixture.audioSession.configurationResetError = resetFailure()
        let activationsBeforeReset = fixture.audioSession.activationCount
        let playsBeforeReset = fixture.transport.playVolumes.count

        await resetMediaServices(fixture.transport)

        await assertRecoveryNeeded(fixture.model)
        XCTAssertNotNil(fixture.model.audioError)
        XCTAssertEqual(fixture.transport.rebuildCount, 1)
        XCTAssertEqual(fixture.audioSession.configurationResetCount, 1)
        XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset)

        fixture.audioSession.configurationResetError = nil
        fixture.model.retryPlayback()
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertEqual(fixture.transport.seeks.last?.time.seconds, 31.5)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertNil(fixture.model.audioError)
        XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset + 1)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset + 1)
    }

    @MainActor
    func testIdleResetRebuildsAndReconfiguresWithoutSelectingOrStartingMedia() async {
        let fixture = PlaybackTestFixture(volume: 0.17)
        defer { fixture.close() }
        let previousPlayer = fixture.model.player

        await resetMediaServices(fixture.transport)
        fixture.model.retryPlayback()

        XCTAssertFalse(fixture.model.player === previousPlayer)
        XCTAssertEqual(fixture.transport.rebuildCount, 1)
        XCTAssertEqual(fixture.model.player.volume, Float(0.17))
        XCTAssertEqual(fixture.audioSession.configurationResetCount, 1)
        XCTAssertEqual(fixture.audioSession.activationCount, 0)
        XCTAssertEqual(fixture.model.mediaState, .idle)
        XCTAssertNil(fixture.model.episode)
        XCTAssertNil(fixture.model.mediaError)
        XCTAssertNil(fixture.transport.currentItem)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.store.loadRequests.isEmpty)
        XCTAssertTrue(fixture.store.selectedEpisodes.isEmpty)

        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        XCTAssertEqual(fixture.model.mediaState, .ready)
        XCTAssertEqual(fixture.transport.rebuildCount, 1)
        XCTAssertEqual(fixture.audioSession.activationCount, 1)
        XCTAssertEqual(fixture.transport.playVolumes, [Float(0.17)])
    }

    @MainActor
    func testResetDuringAutoplayRejectsLatePersistenceAndQueryResultsAndRetriesTheCompletedEpisodeAtZero() async throws {
        for waitingForQuery in [false, true] {
            for resultArrivesAfterRetry in [false, true] {
                let fixture = PlaybackCompletionFixture()
                defer { fixture.close() }
                let completed = playbackTestEpisode(1)
                let next = playbackTestEpisode(2)
                fixture.manager.startPlayback(completed)
                await completeSavedPosition(fixture.progressStore, at: 0, with: .success(nil))
                await waitUntil { fixture.manager.playback.mediaState == .ready }
                let completedItem = try XCTUnwrap(fixture.transport.currentItem)
                let oldProgress = try XCTUnwrap(fixture.transport.timeObservations.first { $0.interval == 5 })
                fixture.transport.emitDuration(200)
                await waitUntil { fixture.manager.playback.duration == 200 }
                fixture.transport.emitTime(195, every: 5)
                await waitUntil { fixture.progressStore.savedPositions.last?.seconds == 195 }
                fixture.transport.emitTime(200, every: PlaybackModel.displayInterval)
                await waitUntil { fixture.manager.playback.positionFraction == 1 }
                fixture.transport.emitEnd(for: completedItem)
                await waitUntil { fixture.progressStore.resetRequests.count == 1 }
                await waitUntil { if case .loading = fixture.manager.videoState { return true }; return false }
                XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
                if waitingForQuery {
                    await completeEpisodeReset(fixture.progressStore, at: 0)
                    await waitUntil { fixture.library.loadRequests.count == 1 }
                    XCTAssertEqual(fixture.library.loadRequests.count, 1)
                }
                let writesBeforeReset = fixture.progressStore.savedPositions.count
                let playsBeforeReset = fixture.transport.playVolumes.count
                let activationsBeforeReset = fixture.audioSession.activationCount
                let lookupsBeforeReset = fixture.progressStore.loadRequests.count

                await resetMediaServices(fixture.transport)

                await assertRecoveryNeeded(fixture.manager.playback)
                await assertPresentedSelection(completed, in: fixture)
                XCTAssertEqual(fixture.audioSession.configurationResetCount, 1)
                XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset)
                XCTAssertEqual(fixture.progressStore.savedPositions.count, writesBeforeReset,
                               "Recovery must not overwrite a completed episode's zero with its old end time")

                if !resultArrivesAfterRetry {
                    await deliverAutoplayResult(waitingForQuery: waitingForQuery, episodes: [completed, next], in: fixture)
                    await assertRecoveryNeeded(fixture.manager.playback)
                    await assertPresentedSelection(completed, in: fixture)
                }

                fixture.manager.playback.retryPlayback()
                await waitUntil { fixture.manager.playback.mediaState == .ready }
                XCTAssertEqual(fixture.progressStore.loadRequests.count, lookupsBeforeReset,
                               "Completed-episode recovery must use zero even if its asynchronous reset has not returned")
                XCTAssertEqual(fixture.transport.currentTime.seconds, 0)
                XCTAssertEqual(fixture.manager.playback.positionFraction, 0)
                XCTAssertEqual(fixture.manager.playback.mediaState, .ready)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset + 1)
                let recoveredItem = try XCTUnwrap(fixture.transport.currentItem)

                if resultArrivesAfterRetry {
                    await deliverAutoplayResult(waitingForQuery: waitingForQuery, episodes: [completed, next], in: fixture)
                }
                oldProgress.handler(200)
                fixture.transport.emitEnd(for: completedItem, includingCancelled: true)

                await assertPresentedSelection(completed, in: fixture)
                XCTAssertTrue(fixture.transport.currentItem === recoveredItem)
                XCTAssertEqual(fixture.manager.playback.mediaState, .ready)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset + 1)
                XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
                XCTAssertEqual(fixture.library.loadRequests.count, waitingForQuery ? 1 : 0)
                XCTAssertEqual(fixture.progressStore.savedPositions.count, writesBeforeReset)
            }
        }
    }

    @MainActor
    func testResetAfterDismissalDoesNotPresentMediaOrRevivePendingAutoplay() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        fixture.manager.startPlayback(playbackTestEpisode(1))
        await completeSavedPosition(fixture.progressStore, at: 0, with: .success(nil))
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        let item = try XCTUnwrap(fixture.transport.currentItem)
        fixture.transport.emitEnd(for: item)
        await waitUntil { fixture.progressStore.resetRequests.count == 1 }
        fixture.manager.stopPlayback()
        let playsBeforeReset = fixture.transport.playVolumes.count
        let activationsBeforeReset = fixture.audioSession.activationCount

        await resetMediaServices(fixture.transport)
        await completeEpisodeReset(fixture.progressStore, at: 0)
        await fixture.manager.playback.flushProgressWrites()
        fixture.transport.emitEnd(for: item, includingCancelled: true)

        XCTAssertFalse(fixture.manager.isPlaybackPresented)
        XCTAssertEqual(fixture.manager.playback.mediaState, .idle)
        XCTAssertNil(fixture.manager.playback.episode)
        XCTAssertNil(fixture.transport.currentItem)
        XCTAssertTrue(fixture.library.loadRequests.isEmpty)
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReset)
        XCTAssertEqual(fixture.audioSession.activationCount, activationsBeforeReset)
        guard case .loading = fixture.manager.videoState else {
            return XCTFail("Reset must preserve the dismissed presentation")
        }
    }

    @MainActor
    private func assertRecoveryNeeded(_ model: PlaybackModel, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil(file: file, line: line) { model.mediaError != nil }
        guard case let .failed(message) = model.mediaState else {
            return XCTFail("Expected recovery to require an explicit Retry Playback", file: file, line: line)
        }
        XCTAssertFalse(message.isEmpty, file: file, line: line)
        XCTAssertTrue(model.isPaused, file: file, line: line)
    }

    @MainActor
    private func assertPresentedSelection(_ episode: TelevisionEpisode, in fixture: PlaybackCompletionFixture,
                                          file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil(file: file, line: line) {
            if case let .playingTelevisionEpisode(selected) = fixture.manager.videoState { return selected.id == episode.id }
            return false
        }
        XCTAssertTrue(fixture.manager.isPlaybackPresented, file: file, line: line)
        XCTAssertEqual(fixture.manager.playback.episode?.id, episode.id, file: file, line: line)
        guard case let .playingTelevisionEpisode(selected) = fixture.manager.videoState else {
            return XCTFail("Recovery must present the selected episode and its Retry Playback control", file: file, line: line)
        }
        XCTAssertEqual(selected.id, episode.id, file: file, line: line)
    }

    @MainActor
    private func deliverAutoplayResult(waitingForQuery: Bool, episodes: [TelevisionEpisode], in fixture: PlaybackCompletionFixture,
                                       file: StaticString = #filePath, line: UInt = #line) async {
        if waitingForQuery {
            await completeEpisodeQuery(fixture.library, at: 0, with: .success(episodes), file: file, line: line)
        } else {
            await completeEpisodeReset(fixture.progressStore, at: 0, file: file, line: line)
            await fixture.manager.playback.flushProgressWrites()
        }
    }

    private func mediaTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private func resetFailure() -> Error {
        NSError(domain: "PlaybackMediaServicesResetTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The media service is unavailable"])
    }

    private enum PlaybackPhase: CaseIterable, Equatable {
        case playing, paused, pendingSeek, completedSeek
    }

    private enum PreparationPhase: CaseIterable, Equatable {
        case unknown, lookup, pendingSeek, unfinishedSeek
    }
}
