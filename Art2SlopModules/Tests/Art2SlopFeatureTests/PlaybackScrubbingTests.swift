import AVFoundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackScrubbingTests: XCTestCase {
    @MainActor
    func testTranscriptClockFollowsPlaybackBeforeDurationAndTracksTheResolvedFrame() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        let episode = playbackTestEpisode(1)
        await startReadyPlayback(fixture, episode: episode)
        for time in [20.0, 20.1, 20.2] {
            player.emitTime(time, every: PlaybackModel.displayInterval)
            await waitUntil { model.displaySeconds == time }
            XCTAssertEqual(model.positionFraction, 0)
        }
        player.emitDuration(200)
        await waitUntil { model.duration == 200 }
        XCTAssertEqual(model.displaySeconds, 20.2)

        model.beginSeeking()
        model.updateSeeking(to: 0.75)
        XCTAssertEqual(model.displaySeconds, 150)
        model.updateSeeking(to: 0.1)
        XCTAssertEqual(model.displaySeconds, 20)
        model.endSeeking()
        await completePlaybackSeek(model, player, at: 0, finished: true,
                                   resolvedTime: CMTime(seconds: 19.875, preferredTimescale: 1_000))
        XCTAssertEqual(model.displaySeconds, 19.875)
        let frame = try XCTUnwrap(model.pauseForCaption(of: .episode(episode)))
        XCTAssertEqual(frame.seconds, model.displaySeconds)
    }

    @MainActor
    func testDragSkipsSupersededFramesAndReusesTheLastPreviewOnRelease() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        await startReadyPlayback(fixture, duration: 200)
        let plays = player.playVolumes.count

        model.beginSeeking()
        model.updateSeeking(to: 0.2)
        await waitUntil { player.seeks.count == 1 }
        model.updateSeeking(to: 0.4)
        model.updateSeeking(to: 0.7)
        XCTAssertEqual(model.positionFraction, 0.7)
        XCTAssertEqual(player.seeks.count, 1)
        XCTAssertTrue(player.completeSeek(at: 0, finished: true))
        await waitUntil { player.seeks.count == 2 }
        XCTAssertEqual(player.seeks.map { $0.time.seconds }, [40, 140])
        XCTAssertTrue(player.seeks.allSatisfy { $0.precise && !$0.cancellationRequested })

        player.emitTime(40, every: PlaybackModel.displayInterval)
        player.emitTime(40, every: 5)
        XCTAssertTrue(player.completeSeek(at: 1, finished: true))
        await waitUntil { player.seeks.last?.hasReturned == true }
        await model.flushProgressWrites()
        XCTAssertEqual(player.currentTime.seconds, 140)
        XCTAssertEqual(model.positionFraction, 0.7)
        XCTAssertTrue(model.isSeeking && model.isPaused)
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
        XCTAssertEqual(player.playVolumes.count, plays)

        model.endSeeking()
        await model.flushProgressWrites()
        XCTAssertEqual(player.seeks.count, 2)
        XCTAssertFalse(model.isSeeking)
        XCTAssertEqual(fixture.store.savedPositions.map { $0.seconds }, [140])
        XCTAssertEqual(player.playVolumes.count, plays + 1)
    }

    @MainActor
    func testCorrectedDurationUpdatesThePreviewButStopDoesNotSaveIt() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        await startReadyPlayback(fixture, duration: 200)
        model.beginSeeking()
        model.updateSeeking(to: 0.5)
        await waitUntil { player.seeks.count == 1 }
        player.emitDuration(180)
        await waitUntil { model.duration == 180 }
        XCTAssertTrue(player.completeSeek(at: 0, finished: true))
        await waitUntil { player.seeks.count == 2 }
        XCTAssertTrue(player.completeSeek(at: 1, finished: true))
        await waitUntil { player.seeks.last?.hasReturned == true }
        XCTAssertEqual(player.currentTime.seconds, 90)
        XCTAssertEqual(model.positionFraction, 0.5)
        model.stop()
        model.endSeeking()
        await model.flushProgressWrites()
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
        XCTAssertEqual(player.seeks.count, 2)
    }

    @MainActor
    func testPausedReleaseWaitsForFinalTargetAndIgnoresLateDragValues() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        await startReadyPlayback(fixture, duration: 200)
        model.pause()
        await model.flushProgressWrites()
        let writes = fixture.store.savedPositions.count

        model.beginSeeking()
        model.updateSeeking(to: 0.6)
        await waitUntil { player.seeks.count == 1 }
        model.updateSeeking(to: 0.3)
        model.endSeeking()
        model.updateSeeking(to: 0.8)
        XCTAssertTrue(player.completeSeek(at: 0, finished: true))
        await waitUntil { player.seeks.count == 2 }
        XCTAssertEqual(player.seeks.map { $0.time.seconds }, [120, 60])
        XCTAssertEqual(model.positionFraction, 0.3)
        XCTAssertTrue(model.isSeeking)
        XCTAssertEqual(fixture.store.savedPositions.count, writes)
        await completePlaybackSeek(model, player, at: 1, finished: true,
                                   resolvedTime: CMTime(seconds: 59.75, preferredTimescale: 600))
        await model.flushProgressWrites()
        XCTAssertEqual(model.positionFraction, 59.75 / 200, accuracy: 0.000_001)
        XCTAssertTrue(model.isPaused)
        XCTAssertEqual(fixture.store.savedPositions.dropFirst(writes).map { $0.seconds }, [59.75])
    }

    @MainActor
    func testDraggingToTheEndCanBeReversedWithoutFinishingTheItem() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        await startReadyPlayback(fixture, duration: 200)
        let item = try XCTUnwrap(player.currentItem)
        model.beginSeeking()
        model.updateSeeking(to: 1.2)
        await waitUntil { player.seeks.count == 1 }
        XCTAssertEqual(model.positionFraction, 1)
        XCTAssertLessThan(try XCTUnwrap(player.seeks.first).time.seconds, 200)
        player.emitEnd(for: item, includingCancelled: true)
        model.updateSeeking(to: -0.2)
        model.endSeeking()
        XCTAssertTrue(player.completeSeek(at: 0, finished: true))
        await completePlaybackSeek(model, player, at: 1, finished: true)
        XCTAssertEqual(player.currentTime.seconds, 0)
        XCTAssertTrue(fixture.store.resetRequests.isEmpty)
        XCTAssertFalse(model.isPaused)
    }

    @MainActor
    func testSuspensionResamplesTheActualTimeAndDiscardsThePendingTarget() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        await startReadyPlayback(fixture, duration: 200)
        player.currentTime = CMTime(seconds: 12, preferredTimescale: 600)
        model.beginSeeking()
        model.updateSeeking(to: 0.25)
        await waitUntil { player.seeks.count == 1 }
        model.updateSeeking(to: 0.75)
        player.emitSuspension()
        await waitUntil { !model.isSeeking }
        model.updateSeeking(to: 0.9)
        model.endSeeking()
        await completePlaybackSeek(model, player, at: 0, finished: true)
        XCTAssertEqual(model.positionFraction, 12.0 / 200, accuracy: 0.000_001)
        XCTAssertEqual(player.seeks.count, 1)
        XCTAssertTrue(model.isPaused)
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
    }

    @MainActor
    func testFailedPreviewCanRetryAndFailedReleaseShowsThePlayerTime() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        await startReadyPlayback(fixture, duration: 200)
        player.currentTime = CMTime(seconds: 10, preferredTimescale: 600)
        model.beginSeeking()
        model.updateSeeking(to: 0.5)
        await waitUntil { player.seeks.count == 1 }
        XCTAssertTrue(player.completeSeek(at: 0, finished: false))
        await waitUntil { player.seeks.last?.hasReturned == true }
        XCTAssertNil(model.seekError)
        await submitPlaybackSeek(model, player)
        await completePlaybackSeek(model, player, at: 1, finished: false)
        XCTAssertNotNil(model.seekError)
        XCTAssertEqual(model.positionFraction, 0.05, accuracy: 0.000_001)
        XCTAssertTrue(model.isPaused)
        XCTAssertTrue(fixture.store.savedPositions.isEmpty)
    }

    @MainActor
    func testAudioMovesTheClockButSeeksOnlyOnRelease() async throws {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        let model = fixture.model
        let player = fixture.transport
        let file = try XCTUnwrap(TelevisionMediaFile(at: URL(fileURLWithPath: "/library/Interview.m4a")))
        model.load(.file(file), resumeFromSavedPosition: false)
        player.emitDuration(100)
        await waitUntil { model.mediaState == .ready && model.duration == 100 }
        model.beginSeeking()
        model.updateSeeking(to: 0.5)
        model.updateSeeking(to: .nan)
        XCTAssertEqual(model.positionFraction, 0.5)
        XCTAssertTrue(player.seeks.isEmpty)
        await submitPlaybackSeek(model, player)
        await completePlaybackSeek(model, player, at: 0, finished: true)
        XCTAssertEqual(player.currentTime.seconds, 50)
        XCTAssertEqual(player.seeks.count, 1)
    }
}
