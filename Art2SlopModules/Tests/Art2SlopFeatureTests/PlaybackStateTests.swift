import AVFoundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackStateTests: XCTestCase {
    @MainActor
    func testScrubbingPausedPlaybackDoesNotStartIt() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.model.pause()
        let playsBeforeScrub = fixture.transport.playVolumes.count

        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.3
        await submitPlaybackSeek(fixture.model, fixture.transport)
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [60])
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)

        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertFalse(fixture.model.isSeeking)
    }

    @MainActor
    func testScrubbingPlayingPlaybackResumesOnlyAfterASuccessfulSeek() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        let playsBeforeScrub = fixture.transport.playVolumes.count

        fixture.model.beginSeeking()
        XCTAssertTrue(fixture.model.isPaused)
        fixture.model.positionFraction = 0.3
        await submitPlaybackSeek(fixture.model, fixture.transport)
        XCTAssertTrue(fixture.model.isSeeking)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub)

        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub + 1)
        XCTAssertFalse(fixture.model.isPaused)
        XCTAssertFalse(fixture.model.isSeeking)
    }

    @MainActor
    func testUnfinishedSeekStaysPausedIncludingOnTheNextScrub() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        let playsBeforeScrub = fixture.transport.playVolumes.count

        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.3
        await submitPlaybackSeek(fixture.model, fixture.transport)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertFalse(fixture.model.isSeeking)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub)

        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.5
        await submitPlaybackSeek(fixture.model, fixture.transport)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub)
        XCTAssertTrue(fixture.model.isPaused)
    }

    @MainActor
    func testOnlyTheNewestSeekCanResumePlaybackInEitherCallbackOrder() async {
        for olderFinishesFirst in [true, false] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            let playsBeforeScrub = fixture.transport.playVolumes.count

            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.2
            await submitPlaybackSeek(fixture.model, fixture.transport)
            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.7
            await submitPlaybackSeek(fixture.model, fixture.transport)
            XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [40, 140])
            XCTAssertTrue(fixture.transport.seeks[0].cancellationRequested)

            if olderFinishesFirst {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
                XCTAssertTrue(fixture.model.isSeeking)
                XCTAssertTrue(fixture.model.isPaused)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub)
            }

            await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
            XCTAssertFalse(fixture.model.isSeeking)
            XCTAssertFalse(fixture.model.isPaused)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub + 1)

            if !olderFinishesFirst {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)
                XCTAssertFalse(fixture.model.isPaused)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub + 1)
            }
        }
    }

    @MainActor
    func testExplicitPauseCancelsAPendingSeekAndRejectsItsLateResume() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.4
        await submitPlaybackSeek(fixture.model, fixture.transport)
        let playsBeforePause = fixture.transport.playVolumes.count

        fixture.model.pause()
        XCTAssertTrue(fixture.transport.seeks[0].cancellationRequested)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforePause)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertFalse(fixture.model.isSeeking)

        fixture.model.play()
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforePause + 1)
    }

    @MainActor
    func testReplacementAndStopRejectPendingUserSeekCompletions() async {
        for replacingEpisode in [true, false] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.4
            await submitPlaybackSeek(fixture.model, fixture.transport)

            if replacingEpisode {
                await startReadyPlayback(fixture, episode: playbackTestEpisode(2))
            } else {
                fixture.model.stop()
            }
            let playsAfterCommand = fixture.transport.playVolumes.count
            await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsAfterCommand)
            XCTAssertFalse(fixture.model.isSeeking)
            XCTAssertEqual(fixture.model.positionFraction, 0)
            if replacingEpisode {
                XCTAssertEqual(fixture.model.episode?.id, playbackTestEpisode(2).id)
                XCTAssertFalse(fixture.model.isPaused)
            } else {
                XCTAssertNil(fixture.model.episode)
                XCTAssertNil(fixture.transport.currentItem)
                XCTAssertTrue(fixture.model.isPaused)
            }
        }
    }

    @MainActor
    func testPauseBeforePositionLookupReturnsPreventsRestoration() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.model.load(playbackTestEpisode(1))
        await waitUntil { fixture.store.loadRequests.count == 1 }

        fixture.model.pause()
        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        XCTAssertTrue(fixture.transport.seeks.isEmpty)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.model.isPaused)

        fixture.model.play()
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
    }

    @MainActor
    func testPauseDuringRestoreSeekPreventsItsLateResume() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.model.load(playbackTestEpisode(1))
        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        await waitUntil { fixture.transport.seeks.count == 1 }

        fixture.model.pause()
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.model.isPaused)
    }

    @MainActor
    func testPositionAndPersistenceWaitUntilSavedPositionRestorationFinishes() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        let events = PlaybackEventRecorder(fixture.model)
        fixture.model.load(episode)
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }

        // Neither initial zero nor an interim end position may replace saved
        // progress or finish the episode while its saved position is loading.
        for seconds in [0.0, 200.0] {
            let loadingSamples = fixture.transport.currentItemReadCount
            fixture.transport.emitTime(seconds, every: PlaybackModel.displayInterval)
            fixture.transport.emitTime(seconds, every: 5)
            // One tick per stream makes two item-identity samples an explicit
            // acknowledgement that both consumers ran during this phase.
            await waitUntil { fixture.transport.currentItemReadCount >= loadingSamples + 2 }
        }
        await fixture.model.flushProgressWrites()
        XCTAssertEqual(fixture.model.duration, 200)
        XCTAssertEqual(fixture.model.positionFraction, 0)
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
        XCTAssertEqual(events.endedEpisodes.count, 0)

        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        await waitUntil { fixture.transport.seeks.count == 1 }
        // The same protection lasts through the native restoration seek.
        for seconds in [0.0, 200.0] {
            let seekingSamples = fixture.transport.currentItemReadCount
            fixture.transport.emitTime(seconds, every: PlaybackModel.displayInterval)
            fixture.transport.emitTime(seconds, every: 5)
            await waitUntil { fixture.transport.currentItemReadCount >= seekingSamples + 2 }
        }
        await fixture.model.flushProgressWrites()
        XCTAssertEqual(fixture.model.positionFraction, 0)
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
        XCTAssertEqual(events.endedEpisodes.count, 0)

        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        let resumedSamples = fixture.transport.currentItemReadCount
        fixture.transport.emitTime(80, every: PlaybackModel.displayInterval)
        await waitUntil { fixture.transport.currentItemReadCount > resumedSamples }
        XCTAssertEqual(fixture.model.positionFraction, 0.4)
        fixture.transport.emitTime(85, every: 5)
        await waitUntil { fixture.store.savedPositions.count == 1 }
        await fixture.model.flushProgressWrites()
        XCTAssertEqual(fixture.model.positionFraction, 0.4)
        XCTAssertEqual(fixture.store.savedPositions.map(\.seconds), [85])
        XCTAssertEqual(fixture.store.savedPositions.map { $0.episode.id }, [episode.id])
        XCTAssertEqual(events.endedEpisodes.count, 0)
    }

    @MainActor
    func testUserSeekSupersedesEitherPhaseOfSavedPositionRestoration() async {
        for lookupAlreadyFinished in [false, true] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            fixture.model.load(playbackTestEpisode(1))
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            await waitUntil { fixture.store.loadRequests.count == 1 }
            if lookupAlreadyFinished {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                await waitUntil { fixture.transport.seeks.count == 1 }
            }

            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.2
            await submitPlaybackSeek(fixture.model, fixture.transport)
            if lookupAlreadyFinished {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
                XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [80, 40])
            } else {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [40])
            }
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            XCTAssertTrue(fixture.model.isSeeking)

            let userSeekIndex = lookupAlreadyFinished ? 1 : 0
            await completePlaybackSeek(fixture.model, fixture.transport, at: userSeekIndex, finished: true)
            XCTAssertEqual(fixture.transport.playVolumes.count, 1)
            XCTAssertFalse(fixture.model.isPaused)
            XCTAssertFalse(fixture.model.isSeeking)
        }
    }

    @MainActor
    func testUnfinishedRestoreSeekDoesNotStartPlayback() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.model.load(playbackTestEpisode(1))
        await completeSavedPosition(fixture.store, at: 0, with: .success(80))
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.model.isPaused)

        fixture.model.play()
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
    }

    @MainActor
    func testControlsFollowActualPausedWaitingAndPlayingStates() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.transport.updatesStatusForCommands = false
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
        XCTAssertTrue(fixture.model.isPaused, "A play command alone is not evidence of native playback")

        fixture.transport.emitTimeControlStatus(.waitingToPlayAtSpecifiedRate)
        await waitUntil { fixture.model.timeControlStatus == .waitingToPlayAtSpecifiedRate }
        XCTAssertEqual(fixture.model.timeControlStatus, .waitingToPlayAtSpecifiedRate)
        XCTAssertFalse(fixture.model.isPaused, "Waiting playback must still offer a pause command")
        fixture.transport.emitTimeControlStatus(.playing)
        await waitUntil { fixture.model.timeControlStatus == .playing }
        XCTAssertEqual(fixture.model.timeControlStatus, .playing)
        XCTAssertFalse(fixture.model.isPaused)

        fixture.transport.emitTimeControlStatus(.paused)
        await waitUntil { fixture.model.isPaused }
        XCTAssertTrue(fixture.model.isPaused)
        fixture.model.togglePlayback()
        XCTAssertEqual(fixture.transport.playVolumes.count, 2, "The first tap after an automatic pause requests play")
        XCTAssertTrue(fixture.model.isPaused, "Controls continue to reflect the native state until it changes")
    }

    @MainActor
    func testAutomaticPausePreventsASubsequentScrubFromRestartingPlayback() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.transport.emitTimeControlStatus(.paused)
        await waitUntil { fixture.model.isPaused }
        let playsBeforeScrub = fixture.transport.playVolumes.count

        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.4
        await submitPlaybackSeek(fixture.model, fixture.transport)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub)
        XCTAssertTrue(fixture.model.isPaused)

        fixture.model.togglePlayback()
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeScrub + 1)
        XCTAssertFalse(fixture.model.isPaused)
    }

    @MainActor
    func testScrubbingAfterNativePlaybackResumesPreservesPlayingState() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(200)
        await waitUntil { fixture.model.duration == 200 }
        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.2
        await submitPlaybackSeek(fixture.model, fixture.transport)

        fixture.transport.emitSuspension()
        await waitUntil { !fixture.model.isSeeking }
        fixture.transport.emitTimeControlStatus(.paused)
        // Native playback may resume after the interruption, independently of
        // a model command. The cancelled seek must still remain invalidated.
        fixture.transport.emitTimeControlStatus(.playing)
        await waitUntil { fixture.model.timeControlStatus == .playing }
        let playsBeforeNewScrub = fixture.transport.playVolumes.count
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeNewScrub)

        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.4
        await submitPlaybackSeek(fixture.model, fixture.transport)
        await completePlaybackSeek(fixture.model, fixture.transport, at: 1, finished: true)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeNewScrub + 1)
        XCTAssertFalse(fixture.model.isPaused)
    }

    @MainActor
    func testSuspensionCancelsIntentWhileDraggingOrWaitingForASeek() async {
        for seekAlreadySubmitted in [false, true] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.model.duration == 200 }
            fixture.model.beginSeeking()
            fixture.model.positionFraction = 0.4
            if seekAlreadySubmitted { await submitPlaybackSeek(fixture.model, fixture.transport) }
            let playsBeforeSuspension = fixture.transport.playVolumes.count
            XCTAssertTrue(fixture.model.isPaused)

            // Interruption/headphone removal can happen while native status is
            // already paused for the seek, so no new status transition is needed.
            fixture.transport.emitSuspension()
            await waitUntil { !fixture.model.isSeeking }
            fixture.model.endSeeking()
            if seekAlreadySubmitted {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
            } else {
                XCTAssertTrue(fixture.transport.seeks.isEmpty)
            }
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeSuspension)
            XCTAssertTrue(fixture.model.isPaused)
            XCTAssertFalse(fixture.model.isSeeking)

            fixture.model.play()
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeSuspension + 1)
        }
    }

    @MainActor
    func testSuspensionCancelsBothPositionRestorationPhases() async {
        for lookupAlreadyFinished in [false, true] {
            let fixture = PlaybackTestFixture()
            defer { fixture.close() }
            fixture.model.load(playbackTestEpisode(1))
            await waitUntil { fixture.store.loadRequests.count == 1 }
            if lookupAlreadyFinished {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                await waitUntil { fixture.transport.seeks.count == 1 }
            }

            fixture.transport.emitSuspension()
            await waitUntil { !fixture.model.isPreparing }
            if lookupAlreadyFinished {
                await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
            } else {
                await completeSavedPosition(fixture.store, at: 0, with: .success(80))
                XCTAssertTrue(fixture.transport.seeks.isEmpty)
            }
            XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
            XCTAssertTrue(fixture.model.isPaused)
        }
    }

    @MainActor
    func testNativeSuspensionObservationForwardsOnlyPauseCausingAudioEvents() async {
        let transport = AVPlaybackPlayer()
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        let events = transport.suspensionEvents()
        var suspensions = 0
        let consumer = Task {
            for await _ in events {
                guard !Task.isCancelled else { return }
                suspensions += 1
            }
        }
        defer { consumer.cancel() }

        center.post(name: AVAudioSession.interruptionNotification, object: session, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue
        ])
        center.post(name: AVAudioSession.routeChangeNotification, object: session, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue
        ])
        center.post(name: AVAudioSession.interruptionNotification, object: session, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
        ])
        center.post(name: AVAudioSession.routeChangeNotification, object: session, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        ])
        await waitUntil { suspensions == 2 }

        consumer.cancel()
        await consumer.value
        center.post(name: AVAudioSession.interruptionNotification, object: session, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
        ])
        XCTAssertEqual(suspensions, 2, "Cancelled consumption must no longer forward suspension")
    }
}
