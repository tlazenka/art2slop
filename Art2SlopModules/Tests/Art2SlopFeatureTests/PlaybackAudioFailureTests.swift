import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackAudioFailureTests: XCTestCase {
    @MainActor
    func testInitialActivationFailureKeepsThePreparedItemPaused() async {
        let fixture = PlaybackTestFixture(volume: 0.24)
        defer { fixture.close() }
        fixture.audioSession.activationError = sessionError("Activation is unavailable")
        let episode = playbackTestEpisode(1)

        await startReadyPlayback(fixture, episode: episode)

        XCTAssertEqual(fixture.audioSession.activationCount, 1)
        XCTAssertEqual(fixture.audioSession.deactivationCount, 0)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertEqual(fixture.transport.timeControlStatus, .paused)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertNotNil(fixture.model.audioError)
        XCTAssertNotNil(fixture.transport.currentItem)
        XCTAssertEqual(fixture.model.episode?.id, episode.id)
        XCTAssertEqual(fixture.transport.volume, Float(0.24))
    }

    @MainActor
    func testExplicitActivationRetryKeepsThePlayerItemAndSelectedVolume() async throws {
        let fixture = PlaybackTestFixture(volume: 0.23)
        defer { fixture.close() }
        fixture.audioSession.activationError = sessionError("Try activation again")
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        let player = fixture.model.player
        let item = try XCTUnwrap(fixture.transport.currentItem)
        XCTAssertNotNil(fixture.model.audioError)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)

        fixture.volumeSettings.setVolume(0.37)
        fixture.audioSession.activationError = nil
        fixture.model.play()

        XCTAssertEqual(fixture.audioSession.activationCount, 2)
        XCTAssertEqual(fixture.audioSession.deactivationCount, 0)
        XCTAssertTrue(fixture.model.player === player)
        XCTAssertTrue(fixture.transport.currentItem === item)
        XCTAssertEqual(fixture.transport.playVolumes, [Float(0.37)])
        XCTAssertEqual(fixture.defaults.userDefaults.double(forKey: "volumeSetting"), 0.37)
        XCTAssertFalse(fixture.model.isPaused)
        XCTAssertEqual(fixture.model.timeControlStatus, .playing)
        XCTAssertNil(fixture.model.audioError)
    }

    @MainActor
    func testDeactivationFailureDoesNotUndoPauseAndNextPlayReactivates() async {
        let fixture = PlaybackTestFixture()
        defer {
            fixture.audioSession.deactivationError = nil
            fixture.close()
        }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.audioSession.deactivationError = sessionError("Session release is busy")

        fixture.model.pause()

        XCTAssertEqual(fixture.audioSession.deactivationCount, 1)
        XCTAssertEqual(fixture.transport.timeControlStatus, .paused)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertNotNil(fixture.model.audioError)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)

        // A failed deactivation does not establish that the session is still
        // active. A subsequent explicit play must try activation again.
        fixture.audioSession.deactivationError = nil
        fixture.model.play()
        XCTAssertEqual(fixture.audioSession.activationCount, 2)
        XCTAssertEqual(fixture.transport.playVolumes.count, 2)
        XCTAssertFalse(fixture.model.isPaused)
        XCTAssertNil(fixture.model.audioError)
    }

    @MainActor
    func testTemporarySeeksKeepTheActiveAudioSession() async {
        let fixture = PlaybackTestFixture(volume: 0.18)
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(120)
        await waitUntil { fixture.model.duration == 120 }
        XCTAssertEqual(fixture.audioSession.activationCount, 1)
        XCTAssertEqual(fixture.audioSession.deactivationCount, 0)

        for fraction in [0.25, 0.75] {
            let seek = fixture.transport.seeks.count
            fixture.model.beginSeeking()
            fixture.model.positionFraction = fraction
            await submitPlaybackSeek(fixture.model, fixture.transport)
            XCTAssertTrue(fixture.model.isSeeking)
            XCTAssertEqual(fixture.transport.timeControlStatus, .paused)
            XCTAssertEqual(fixture.audioSession.activationCount, 1)
            XCTAssertEqual(fixture.audioSession.deactivationCount, 0)

            await completePlaybackSeek(fixture.model, fixture.transport, at: seek, finished: true)
            XCTAssertFalse(fixture.model.isSeeking)
            XCTAssertFalse(fixture.model.isPaused)
            XCTAssertEqual(fixture.audioSession.activationCount, 1)
            XCTAssertEqual(fixture.audioSession.deactivationCount, 0)
            XCTAssertEqual(fixture.transport.playVolumes.last, Float(0.18))
        }

        fixture.model.pause()
        XCTAssertEqual(fixture.audioSession.deactivationCount, 1)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertNil(fixture.model.audioError)
    }

    @MainActor
    func testFailedRestorationSeekNeverActivatesOrStartsPlayback() async {
        let fixture = PlaybackTestFixture()
        defer { fixture.close() }
        fixture.model.load(playbackTestEpisode(1))
        await completeSavedPosition(fixture.store, at: 0, with: .success(45))
        await waitUntil { fixture.transport.seeks.count == 1 }
        XCTAssertEqual(fixture.transport.seeks.map { $0.time.seconds }, [45])
        XCTAssertEqual(fixture.audioSession.activationCount, 0)

        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: false)

        XCTAssertEqual(fixture.audioSession.activationCount, 0)
        XCTAssertEqual(fixture.audioSession.deactivationCount, 0)
        XCTAssertTrue(fixture.transport.playVolumes.isEmpty)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertFalse(fixture.model.isSeeking)
        XCTAssertNotNil(fixture.transport.currentItem)
    }

    @MainActor
    func testSuspensionRejectsQueuedSeekAndRequiresActivationForExplicitRetry() async {
        let fixture = PlaybackTestFixture(volume: 0.26)
        defer { fixture.close() }
        await startReadyPlayback(fixture, episode: playbackTestEpisode(1))
        fixture.transport.emitDuration(120)
        await waitUntil { fixture.model.duration == 120 }
        fixture.model.beginSeeking()
        fixture.model.positionFraction = 0.5
        await submitPlaybackSeek(fixture.model, fixture.transport)

        fixture.transport.emitSuspension()
        await waitUntil { !fixture.model.isSeeking }
        await completePlaybackSeek(fixture.model, fixture.transport, at: 0, finished: true)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertEqual(fixture.audioSession.activationCount, 1)
        XCTAssertEqual(fixture.audioSession.deactivationCount, 0)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1,
                       "A queued seek must not restart playback after the session is interrupted")

        fixture.audioSession.activationError = sessionError("The interrupted session is not ready")
        fixture.model.play()
        XCTAssertEqual(fixture.audioSession.activationCount, 2)
        XCTAssertEqual(fixture.transport.playVolumes.count, 1)
        XCTAssertTrue(fixture.model.isPaused)
        XCTAssertNotNil(fixture.model.audioError)

        fixture.audioSession.activationError = nil
        fixture.model.play()
        XCTAssertEqual(fixture.audioSession.activationCount, 3)
        XCTAssertEqual(fixture.transport.playVolumes, [Float(0.26), Float(0.26)])
        XCTAssertFalse(fixture.model.isPaused)
        XCTAssertNil(fixture.model.audioError)
    }

    private func sessionError(_ description: String) -> NSError {
        NSError(domain: "PlaybackAudioFailureTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: description])
    }
}
