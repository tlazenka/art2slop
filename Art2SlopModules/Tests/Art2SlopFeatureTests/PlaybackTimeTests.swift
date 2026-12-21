import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

/// Wrapped's time watched comes from PlaybackModel's .played events. The
/// test clock only moves when a test advances it.
final class PlaybackTimeTests: XCTestCase {
    @MainActor
    func testOnlyTimeSpentPlayingIsReported() async throws {
        let clock = TestPlayTimeClock()
        let fixture = PlaybackTestFixture(playTimeClock: clock)
        defer { fixture.close() }
        let events = PlaybackEventRecorder(fixture.model)
        let episode = playbackTestEpisode(1)
        await startReadyPlayback(fixture, episode: episode)
        await waitUntil { fixture.model.timeControlStatus == .playing }

        clock.advance(by: .seconds(90))
        fixture.model.pause()
        await waitUntil { events.played.count == 1 }
        XCTAssertEqual(events.played.first?.id, episode.id)
        XCTAssertEqual(events.played.first?.seconds ?? 0, 90, accuracy: 0.001)

        // Ten paused minutes are not playing time.
        clock.advance(by: .seconds(600))
        fixture.model.play()
        await waitUntil { fixture.model.timeControlStatus == .playing }
        clock.advance(by: .seconds(30))
        fixture.model.pause()
        await waitUntil { events.played.count == 2 }
        XCTAssertEqual(events.played.last?.seconds ?? 0, 30, accuracy: 0.001)
    }

    @MainActor
    func testContinuousPlayIsReportedEveryFiveMinutesAndWhenStopped() async throws {
        let clock = TestPlayTimeClock()
        let fixture = PlaybackTestFixture(playTimeClock: clock)
        defer { fixture.close() }
        let events = PlaybackEventRecorder(fixture.model)
        await startReadyPlayback(fixture)
        await waitUntil { fixture.model.timeControlStatus == .playing }

        // A checkpoint under five minutes keeps counting; one over reports.
        clock.advance(by: .seconds(100))
        fixture.transport.emitTime(100, every: 5)
        clock.advance(by: .seconds(205))
        fixture.transport.emitTime(305, every: 5)
        await waitUntil { events.played.count == 1 }
        XCTAssertEqual(events.played[0].seconds, 305, accuracy: 0.001)

        clock.advance(by: .seconds(20))
        fixture.model.stop()
        await waitUntil { events.played.count == 2 }
        XCTAssertEqual(events.played[1].seconds, 20, accuracy: 0.001)
    }

    @MainActor
    func testEachItemIsCreditedWithItsOwnTime() async throws {
        let clock = TestPlayTimeClock()
        let fixture = PlaybackTestFixture(playTimeClock: clock)
        defer { fixture.close() }
        let events = PlaybackEventRecorder(fixture.model)
        let first = playbackTestEpisode(1)
        let second = playbackTestEpisode(2)
        await startReadyPlayback(fixture, episode: first)
        await waitUntil { fixture.model.timeControlStatus == .playing }
        clock.advance(by: .seconds(42))

        fixture.model.load(second, resumeFromSavedPosition: false)
        await waitUntil { events.played.count == 1 }
        XCTAssertEqual(events.played[0].id, first.id)
        XCTAssertEqual(events.played[0].seconds, 42, accuracy: 0.001)

        await waitUntil { fixture.model.mediaState == .ready && fixture.model.timeControlStatus == .playing }
        clock.advance(by: .seconds(7))
        fixture.model.pause()
        await waitUntil { events.played.count == 2 }
        XCTAssertEqual(events.played[1].id, second.id)
        XCTAssertEqual(events.played[1].seconds, 7, accuracy: 0.001)
    }

    @MainActor
    func testUnderASecondWaitsToBeAddedToTheItemsNextPlay() async throws {
        let clock = TestPlayTimeClock()
        let fixture = PlaybackTestFixture(playTimeClock: clock)
        defer { fixture.close() }
        let events = PlaybackEventRecorder(fixture.model)
        await startReadyPlayback(fixture)
        await waitUntil { fixture.model.timeControlStatus == .playing }

        clock.advance(by: .milliseconds(400))
        fixture.model.pause()
        fixture.model.play()
        await waitUntil { fixture.model.timeControlStatus == .playing }
        clock.advance(by: .milliseconds(700))
        fixture.model.pause()

        await waitUntil { events.played.count == 1 }
        XCTAssertEqual(events.played[0].seconds, 1.1, accuracy: 0.001)
    }
}
