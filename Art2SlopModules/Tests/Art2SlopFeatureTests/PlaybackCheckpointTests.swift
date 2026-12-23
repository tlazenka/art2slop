import AVFoundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackCheckpointTests: XCTestCase {
    @MainActor
    func testPausedUserSeekSavesItsResolvedTimeWithoutWaitingForAPeriodicTick() async throws {
        for (requested, resolved) in [(60.0, 59.75), (0.0, 0.0)] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            let episode = playbackTestEpisode(1)
            await startReadyPlayback(fixture, episode: episode)
            let progressObservation = try XCTUnwrap(fixture.transport.timeObservations.first { $0.interval == 5 })
            let displayObservation = try XCTUnwrap(fixture.transport.timeObservations.first { $0.interval == PlaybackModel.displayInterval })
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            fixture.transport.currentTime = CMTime(seconds: 12.5, preferredTimescale: 600)
            fixture.model.pause()
            await fixture.model.flushProgressWrites()
            let writesBeforeSeek = fixture.store.savedPositions.count
            let playsBeforeSeek = fixture.transport.playVolumes.count

            fixture.model.beginSeeking()
            fixture.model.positionFraction = requested / 200
            await submitPlaybackSeek(fixture.model, fixture.transport)
            XCTAssertEqual(fixture.transport.seeks[0].time.seconds, requested)
            XCTAssertEqual(fixture.store.savedPositions.count, writesBeforeSeek)
            await completePlaybackSeek(fixture.model, fixture.transport,
                at: 0, finished: true,
                resolvedTime: CMTime(seconds: resolved, preferredTimescale: 600)
            )
            await fixture.model.flushProgressWrites()
            XCTAssertEqual(fixture.store.savedPositions.last?.seconds, resolved,
                           "The seek itself must checkpoint before another timer callback")

            // These queued deliveries carry a pre-seek payload. The native
            // timeline remains at the resolved position when they run.
            let writesBeforeQueuedTick = fixture.store.savedPositions.count
            progressObservation.handler(12.5)
            displayObservation.handler(12.5)
            await waitUntil { fixture.store.savedPositions.count > writesBeforeQueuedTick }
            await fixture.model.flushProgressWrites()

            let checkpoints = fixture.store.savedPositions.dropFirst(writesBeforeSeek)
            XCTAssertFalse(checkpoints.isEmpty, "A paused seek may never receive another periodic callback")
            XCTAssertTrue(checkpoints.allSatisfy { $0.seconds == resolved && $0.episode.id == episode.id })
            XCTAssertEqual(fixture.model.positionFraction, resolved / 200, accuracy: 0.000_001)
            XCTAssertTrue(fixture.model.isPaused)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeSeek)
        }
    }

    @MainActor
    func testPauseStopAndReplacementSampleTheOutgoingItemsCurrentTime() async {
        for command in CheckpointCommand.allCases {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            let outgoing = playbackTestEpisode(1)
            let replacement = playbackTestEpisode(2)
            await startReadyPlayback(fixture, episode: outgoing)
            fixture.transport.emitTime(10, every: 5)
            await waitUntil { fixture.store.savedPositions.last?.seconds == 10 }
            let writesBeforeCommand = fixture.store.savedPositions.count
            // Native playback advances between the last observer delivery and
            // the command. Neither that callback nor slider state is current.
            fixture.transport.currentTime = CMTime(seconds: 13.75, preferredTimescale: 600)

            switch command {
            case .pause: fixture.model.pause()
            case .stop: fixture.model.stop()
            case .replace: await startReadyPlayback(fixture, episode: replacement)
            }

            await fixture.model.flushProgressWrites()
            let checkpoints = fixture.store.savedPositions.dropFirst(writesBeforeCommand)
            XCTAssertFalse(checkpoints.isEmpty, "Missing checkpoint for \(command)")
            XCTAssertTrue(checkpoints.allSatisfy { $0.seconds == 13.75 && $0.episode.id == outgoing.id },
                          "The outgoing native time must stay associated with its episode")
        }
    }

    @MainActor
    func testOldPeriodicAndSeekCallbacksCannotSaveAfterStopOrReplacement() async throws {
        for command in [CheckpointCommand.stop, .replace] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            let outgoingItem = try XCTUnwrap(fixture.transport.currentItem)
            let oldProgressObservation = try XCTUnwrap(fixture.transport.timeObservations.first { $0.interval == 5 })
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            fixture.transport.emitTime(10, every: 5)
            await waitUntil { fixture.store.savedPositions.last?.seconds == 10 }
            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.8
            await submitPlaybackSeek(fixture.model, fixture.transport)

            if command == .replace {
                await startReadyPlayback(fixture, episode: playbackTestEpisode(2))
            } else {
                fixture.model.stop()
            }
            await fixture.model.flushProgressWrites()
            let writesAfterCommand = fixture.store.savedPositions.count
            XCTAssertTrue(fixture.transport.seeks[0].cancellationRequested)

            // Deliver only the canceled observation: emitting a fresh tick to
            // every observer would also legitimately update the new episode.
            oldProgressObservation.handler(160)
            await completePlaybackSeek(fixture.model, fixture.transport,
                at: 0, finished: true, resolvedTime: CMTime(seconds: 160, preferredTimescale: 600)
            )
            XCTAssertEqual(fixture.store.savedPositions.count, writesAfterCommand)
            XCTAssertFalse(fixture.transport.currentItem === outgoingItem)
        }
    }

    @MainActor
    func testInvalidNativeTimesDoNotBecomePauseOrStopCheckpoints() async {
        let invalidTimes: [CMTime] = [
            .invalid, .indefinite, .positiveInfinity, .negativeInfinity,
            CMTime(seconds: -1, preferredTimescale: 600)
        ]
        for invalidTime in invalidTimes {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            let writesBeforeCommand = fixture.store.savedPositions.count
            fixture.transport.currentTime = invalidTime

            fixture.model.pause()
            fixture.model.stop()
            await fixture.model.flushProgressWrites()

            XCTAssertEqual(fixture.store.savedPositions.count, writesBeforeCommand)
        }
    }

    @MainActor
    func testRepeatedCommandsCannotOverwriteAnUnresolvedResumePosition() async {
        for phase in RestorationPhase.allCases {
            for command in [CheckpointCommand.stop, .replace] {
                let fixture = PlaybackTestFixture()
                defer { fixture.close() }
                fixture.model.load(playbackTestEpisode(1))
                await waitUntil { fixture.store.loadRequests.count == 1 }
                if phase != .lookup {
                    await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                    await waitUntil { fixture.transport.seeks.count == 1 }
                    if phase == .failedSeek {
                        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)
                    }
                }

                // Cancellation clears the request flags, but it has not made
                // the native item's initial zero a resolved playback position.
                fixture.model.pause()
                fixture.model.pause()
                fixture.transport.emitTime(0, every: 5)
                XCTAssertTrue(fixture.store.savedPositions.isEmpty)
                if command == .replace {
                    await startReadyPlayback(fixture, episode: playbackTestEpisode(2))
                } else {
                    fixture.model.stop()
                }

                switch phase {
                case .lookup:
                    await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                case .seeking:
                    await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
                case .failedSeek:
                    break
                }
                await fixture.model.flushProgressWrites()
                XCTAssertTrue(fixture.store.savedPositions.isEmpty,
                              "\(phase) followed by \(command) must preserve the unresolved saved position")
            }
        }
    }

    @MainActor
    func testSuccessfulRestorationEnablesLaterCurrentTimeCheckpoints() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        fixture.model.load(episode)
        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        await completePlaybackSeek(fixture.model, fixture.transport,
            at: 0, finished: true, resolvedTime: CMTime(seconds: 79.75, preferredTimescale: 600)
        )
        await fixture.model.flushProgressWrites()
        XCTAssertTrue(fixture.store.savedPositions.isEmpty,
                      "Restoration alone is not a user seek checkpoint")

        fixture.transport.currentTime = CMTime(seconds: 81.25, preferredTimescale: 600)
        fixture.model.pause()
        await fixture.model.flushProgressWrites()

        XCTAssertEqual(fixture.store.savedPositions.last?.seconds, 81.25)
        XCTAssertEqual(fixture.store.savedPositions.last?.episode.id, episode.id)
    }

    @MainActor
    func testOnlyTheNewestSuccessfulUserSeekCheckpointsItsResolvedPosition() async {
        for olderFinishesFirst in [true, false] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            fixture.transport.currentTime = CMTime(seconds: 12.5, preferredTimescale: 600)

            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.3
            await submitPlaybackSeek(fixture.model, fixture.transport)
            await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)
            XCTAssertTrue(fixture.store.savedPositions.isEmpty, "An unfinished seek cannot commit its requested destination")

            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.2
            await submitPlaybackSeek(fixture.model, fixture.transport)
            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.7
            await submitPlaybackSeek(fixture.model, fixture.transport)
            let obsoleteTime = CMTime(seconds: 39.75, preferredTimescale: 600)
            if olderFinishesFirst {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true, resolvedTime: obsoleteTime)
                XCTAssertTrue(fixture.store.savedPositions.isEmpty)
            }
            await completePlaybackSeek(fixture.model, fixture.transport,
                at: 2, finished: true, resolvedTime: CMTime(seconds: 139.75, preferredTimescale: 600)
            )
            await fixture.model.flushProgressWrites()
            XCTAssertEqual(fixture.store.savedPositions.last?.seconds, 139.75)
            let writesAfterCurrentSeek = fixture.store.savedPositions.count

            if !olderFinishesFirst {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true, resolvedTime: obsoleteTime)
            }
            XCTAssertEqual(fixture.store.savedPositions.count, writesAfterCurrentSeek)
            XCTAssertTrue(fixture.store.savedPositions.allSatisfy { $0.seconds == 139.75 })
        }
    }

    @MainActor
    func testCompletionResetIsNotOverwrittenByEndPauseStopOrReplacement() async throws {
        for command in [CheckpointCommand.stop, .replace] {
            let fixture = PlaybackCompletionFixture()
            defer { fixture.close() }
            let completed = playbackTestEpisode(1)
            let replacement = playbackTestEpisode(2)
            fixture.manager.startPlayback(completed)
            await completeSavedPosition(fixture.progressStore, at: 0, with: .success(nil))
            await waitUntil { fixture.manager.playback.mediaState == .ready }
            let completedItem = try XCTUnwrap(fixture.transport.currentItem)
            let oldProgressObservation = try XCTUnwrap(fixture.transport.timeObservations.first { $0.interval == 5 })
            fixture.transport.emitTime(195, every: 5)
            await waitUntil { fixture.progressStore.savedPositions.last?.seconds == 195 }
            fixture.transport.currentTime = CMTime(seconds: 200, preferredTimescale: 600)
            let writesBeforeEnd = fixture.progressStore.savedPositions.count

            fixture.transport.emitEnd(for: completedItem)
            await waitUntil { fixture.progressStore.resetRequests.count == 1 }
            XCTAssertEqual(fixture.progressStore.savedPositions.count, writesBeforeEnd,
                           "The end handler's internal pause must not checkpoint a completed episode")
            XCTAssertEqual(fixture.progressStore.resetRequests.map { $0.episode.id }, [completed.id])
            await completeEpisodeReset(fixture.progressStore, at: 0)

            if command == .replace {
                fixture.manager.startPlayback(replacement)
                await completeSavedPosition(fixture.progressStore, at: 1, with: .success(nil))
                await waitUntil { fixture.manager.playback.mediaState == .ready }
                fixture.transport.currentTime = CMTime(seconds: 23.5, preferredTimescale: 600)
            }
            fixture.manager.stopPlayback()
            oldProgressObservation.handler(200)
            fixture.transport.emitEnd(for: completedItem, includingCancelled: true)
            await fixture.manager.playback.flushProgressWrites()

            let completedPositions = fixture.progressStore.savedPositions.filter { $0.episode.id == completed.id }
            XCTAssertEqual(completedPositions.map { $0.seconds }, [195],
                           "A later command or queued callback must not undo the completion reset")
            XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
            if command == .replace {
                XCTAssertEqual(fixture.progressStore.savedPositions.last?.episode.id, replacement.id)
                XCTAssertEqual(fixture.progressStore.savedPositions.last?.seconds, 23.5)
            }
        }
    }

    private enum CheckpointCommand: CaseIterable, Equatable {
        case pause, stop, replace
    }

    private enum RestorationPhase: CaseIterable, Equatable {
        case lookup, seeking, failedSeek
    }
}
