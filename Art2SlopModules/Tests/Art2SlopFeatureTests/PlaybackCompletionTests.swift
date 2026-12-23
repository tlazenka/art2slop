import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackCompletionTests: XCTestCase {
    @MainActor
    func testOnlyTheActualEndEventAdvancesAndEachItemCompletesOnce() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        await start(episode, in: fixture)
        let item = try XCTUnwrap(fixture.transport.currentItem)
        let events = PlaybackEventRecorder(fixture.manager.playback)

        fixture.transport.emitDuration(2_700)
        await waitUntil { fixture.manager.playback.duration == 2_700 }
        fixture.transport.emitTime(2_697.3, every: PlaybackModel.displayInterval)
        fixture.transport.emitTime(2_700, every: PlaybackModel.displayInterval)
        await waitUntil { fixture.manager.playback.positionFraction == 1 }
        XCTAssertTrue(events.endedEpisodes.isEmpty)
        XCTAssertTrue(fixture.progressStore.resetRequests.isEmpty)
        XCTAssertTrue(fixture.manager.playHistory.isEmpty)
        XCTAssertTrue(fixture.transport.currentItem === item)
        await assertPlaying(episode, in: fixture)

        await endPlayback(item, in: fixture)
        await waitUntil { events.endedEpisodes.count == 1 }
        XCTAssertEqual(events.endedEpisodes, [episode.id])
        XCTAssertEqual(fixture.progressStore.resetRequests.map(\.episode.id), [episode.id])
        XCTAssertEqual(fixture.manager.playHistory.map(\.id), [episode.id])
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 1)

        // Deliver callbacks already queued before observers were cancelled.
        // They must not complete twice or overwrite the reset with old progress.
        let savedPositions = fixture.progressStore.savedPositions.count
        fixture.transport.emitEnd(for: item, includingCancelled: true)
        fixture.transport.emitTime(2_700, every: 5, includingCancelled: true)
        XCTAssertEqual(events.endedEpisodes, [episode.id])
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 1)
        XCTAssertEqual(fixture.progressStore.savedPositions.count, savedPositions)
    }

    @MainActor
    func testAPlainFileEndsAndAutoplayContinuesWithTheNextFile() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        let files = (1...3).map(playbackTestMediaFile)
        fixture.library.mediaFiles = files
        let events = PlaybackEventRecorder(fixture.manager.playback)

        fixture.manager.startPlayback(files[0])
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        XCTAssertEqual(fixture.manager.playback.media?.id, files[0].id)
        XCTAssertNil(fixture.manager.playback.episode)
        XCTAssertEqual(fixture.progressStore.fileLoads, [files[0].id])
        XCTAssertTrue(fixture.progressStore.selectedEpisodes.isEmpty, "A plain file never becomes a series' current episode")
        let item = try XCTUnwrap(fixture.transport.currentItem)

        fixture.transport.emitEnd(for: item)
        await waitUntil { events.endedEpisodes == [files[0].id] }
        await waitUntil {
            guard case let .playingMediaFile(next) = fixture.manager.videoState else { return false }
            return next.id == files[1].id && fixture.manager.playback.mediaState == .ready
        }
        XCTAssertEqual(fixture.progressStore.fileResets, [files[0].id])
        XCTAssertEqual(fixture.manager.playHistory.map(\.id), [files[0].id])
        XCTAssertEqual(fixture.manager.playback.media?.id, files[1].id)
        XCTAssertEqual(fixture.library.mediaFileLoads, 1)
        XCTAssertTrue(fixture.library.loadRequests.isEmpty, "Finishing a file does not list episodes")
    }

    @MainActor
    func testReplacedAndReplayedItemsCannotCompleteTheCurrentEpisode() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        let first = playbackTestEpisode(1)
        let second = playbackTestEpisode(2)
        await start(first, in: fixture)
        let firstItem = try XCTUnwrap(fixture.transport.currentItem)
        await start(second, in: fixture)
        let secondItem = try XCTUnwrap(fixture.transport.currentItem)

        fixture.transport.emitEnd(for: firstItem, includingCancelled: true)
        XCTAssertTrue(fixture.progressStore.resetRequests.isEmpty)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
        await assertPlaying(second, in: fixture)

        await endPlayback(secondItem, in: fixture)
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        let lookupsBeforeReplay = fixture.progressStore.loadRequests.count
        fixture.manager.onReplayRequest()
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        let replayItem = try XCTUnwrap(fixture.transport.currentItem)
        XCTAssertFalse(secondItem === replayItem)
        XCTAssertEqual(fixture.progressStore.loadRequests.count, lookupsBeforeReplay)
        await assertPlaying(second, in: fixture)

        fixture.transport.emitEnd(for: secondItem, includingCancelled: true)
        fixture.transport.emitEnd(for: firstItem, includingCancelled: true)
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
        XCTAssertTrue(fixture.transport.currentItem === replayItem)

        await completeEpisodeReset(fixture.progressStore, at: 0)
        await fixture.manager.playback.flushProgressWrites()
        await endPlayback(replayItem, in: fixture)
        fixture.transport.emitEnd(for: replayItem, includingCancelled: true)
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 2)
        XCTAssertEqual(fixture.manager.playHistory.map(\.id), [second.id])
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 1)
    }

    @MainActor
    func testDelayedResetCannotRestartDismissedPlayback() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        await start(playbackTestEpisode(1), in: fixture)
        let item = try XCTUnwrap(fixture.transport.currentItem)
        await endPlayback(item, in: fixture)
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        fixture.manager.stopPlayback()
        let replacements = fixture.transport.replacedItems.count
        let plays = fixture.transport.playVolumes.count
        let countAfterDismissal = fixture.manager.numberOfEpisodesAutoPlayed

        fixture.manager.volumeSettings.setVolume(0.8)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, countAfterDismissal,
                       "Changing Settings while no player is presented is not playback activity")
        fixture.transport.emitEnd(for: item, includingCancelled: true)
        await completeEpisodeReset(fixture.progressStore, at: 0)
        await fixture.manager.playback.flushProgressWrites()
        XCTAssertTrue(fixture.library.loadRequests.isEmpty)
        XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        XCTAssertEqual(fixture.transport.replacedItems.count, replacements)
        XCTAssertEqual(fixture.transport.playVolumes.count, plays)
        XCTAssertNil(fixture.transport.currentItem)
        XCTAssertFalse(fixture.manager.isPlaybackPresented)
        assertLoading(in: fixture)
    }

    @MainActor
    func testDelayedEpisodeQueryCannotRestartDismissedPlayback() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        let episodes = (1...3).map(playbackTestEpisode)
        await start(episodes[0], in: fixture)
        let item = try XCTUnwrap(fixture.transport.currentItem)
        await endPlayback(item, in: fixture)
        await completeEpisodeReset(fixture.progressStore, at: 0)
        await waitUntil { fixture.library.loadRequests.count == 1 }
        XCTAssertEqual(fixture.library.loadRequests.count, 1)
        fixture.manager.stopPlayback()
        let replacements = fixture.transport.replacedItems.count
        let plays = fixture.transport.playVolumes.count
        let lookups = fixture.progressStore.loadRequests.count

        await completeEpisodeQuery(fixture.library, at: 0, with: .success(episodes))
        XCTAssertEqual(fixture.transport.replacedItems.count, replacements)
        XCTAssertEqual(fixture.transport.playVolumes.count, plays)
        XCTAssertEqual(fixture.progressStore.loadRequests.count, lookups)
        XCTAssertNil(fixture.transport.currentItem)
        XCTAssertFalse(fixture.manager.isPlaybackPresented)
        assertLoading(in: fixture)
    }

    @MainActor
    func testPendingAdvanceCannotOverrideANewSelectionOrReplay() async throws {
        let fixture = PlaybackCompletionFixture()
        defer { fixture.close() }
        let episodes = (1...4).map(playbackTestEpisode)
        await start(episodes[0], in: fixture)
        let originalItem = try XCTUnwrap(fixture.transport.currentItem)
        await endPlayback(originalItem, in: fixture)

        // Selection wins immediately while its saved-position lookup waits for
        // the prior episode's durable reset to finish.
        let replacementLookup = fixture.progressStore.loadRequests.count
        fixture.manager.startPlayback(episodes[2])
        let selectedItem = try XCTUnwrap(fixture.transport.currentItem)
        XCTAssertEqual(fixture.manager.playback.episode?.id, episodes[2].id)
        await completeEpisodeReset(fixture.progressStore, at: 0)
        await completeSavedPosition(fixture.progressStore, at: replacementLookup, with: .success(nil))
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        XCTAssertTrue(fixture.library.loadRequests.isEmpty)
        XCTAssertTrue(fixture.transport.currentItem === selectedItem)
        await assertPlaying(episodes[2], in: fixture)

        await endPlayback(selectedItem, in: fixture)
        await completeEpisodeReset(fixture.progressStore, at: 1)
        await waitUntil { fixture.library.loadRequests.count == 1 }
        XCTAssertEqual(fixture.library.loadRequests.count, 1)

        // Replay wins while the next-episode query is still pending. An obsolete
        // result would otherwise replace this replay with the fourth episode.
        fixture.manager.onReplayRequest()
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        let replayItem = try XCTUnwrap(fixture.transport.currentItem)
        XCTAssertFalse(replayItem === selectedItem)
        let plays = fixture.transport.playVolumes.count
        let lookups = fixture.progressStore.loadRequests.count
        await completeEpisodeQuery(fixture.library, at: 0, with: .success(episodes))
        XCTAssertTrue(fixture.transport.currentItem === replayItem)
        XCTAssertEqual(fixture.transport.playVolumes.count, plays)
        XCTAssertEqual(fixture.progressStore.loadRequests.count, lookups)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
        await assertPlaying(episodes[2], in: fixture)
    }

    @MainActor
    func testAnObsoleteAutoplaySessionCannotReplaceOrStopARepreparedPlayer() async throws {
        for result in PendingAutoplayResult.allCases {
            let fixture = PlaybackCompletionFixture()
            defer { fixture.close() }
            let completed = playbackTestEpisode(1)
            let next = playbackTestEpisode(2)
            await start(completed, in: fixture)
            let completedItem = try XCTUnwrap(fixture.transport.currentItem)
            await endPlayback(completedItem, in: fixture)
            if result != .reset {
                await completeEpisodeReset(fixture.progressStore, at: 0)
                await waitUntil { fixture.library.loadRequests.count == 1 }
            }

            // Change only the model's session. This isolates session validation
            // from AppManager's separate request cancellation: native recovery
            // and retry can change this token before its event consumer runs.
            let obsoleteSession = fixture.manager.playback.sessionID
            fixture.manager.playback.load(completed, resumeFromSavedPosition: false)
            await waitUntil { fixture.manager.playback.mediaState == .ready }
            let preparedItem = try XCTUnwrap(fixture.transport.currentItem)
            let plays = fixture.transport.playVolumes.count
            XCTAssertNotEqual(fixture.manager.playback.sessionID, obsoleteSession)
            XCTAssertFalse(preparedItem === completedItem)

            switch result {
            case .reset:
                await completeEpisodeReset(fixture.progressStore, at: 0)
                await fixture.manager.playback.flushProgressWrites()
                XCTAssertTrue(fixture.library.loadRequests.isEmpty)
            case .querySuccess:
                await completeEpisodeQuery(fixture.library, at: 0, with: .success([completed, next]))
            case .queryFailure:
                let error = NSError(domain: "PlaybackCompletionTests", code: 1)
                await completeEpisodeQuery(fixture.library, at: 0, with: .failure(error))
            }

            XCTAssertTrue(fixture.transport.currentItem === preparedItem)
            XCTAssertEqual(fixture.manager.playback.episode?.id, completed.id)
            XCTAssertEqual(fixture.manager.playback.mediaState, .ready)
            XCTAssertEqual(fixture.transport.playVolumes.count, plays)
            XCTAssertTrue(fixture.manager.isPlaybackPresented)
            XCTAssertEqual(fixture.progressStore.loadRequests.count, 1)
        }
    }

    @MainActor
    func testChangingVolumeDuringPendingCompletionResetsTheAutoplayLimit() async throws {
        let fixture = PlaybackCompletionFixture(volume: 0.2)
        defer { fixture.close() }
        let episodes = (1...4).map(playbackTestEpisode)
        await start(episodes[0], in: fixture)
        try await finishAndAdvance(in: fixture, episodes: episodes)
        try await finishAndAdvance(in: fixture, episodes: episodes)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 2)
        await assertPlaying(episodes[2], in: fixture)

        let thirdItem = try XCTUnwrap(fixture.transport.currentItem)
        await endPlayback(thirdItem, in: fixture)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 3)
        XCTAssertTrue(fixture.manager.isPlaybackPresented)
        fixture.manager.volumeSettings.setVolume(0.65)
        await waitUntil { fixture.manager.numberOfEpisodesAutoPlayed == 0 && fixture.transport.volume == Float(0.65) }
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
        XCTAssertEqual(fixture.transport.volume, Float(0.65))

        await completeEpisodeReset(fixture.progressStore, at: 2)
        await completeEpisodeQuery(fixture.library, at: 2, with: .success(episodes))
        await completeSavedPosition(fixture.progressStore, at: 3, with: .success(nil))
        await assertPlaying(episodes[3], in: fixture)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
        XCTAssertEqual(fixture.manager.playHistory.map(\.id), episodes.prefix(3).map(\.id))
        XCTAssertEqual(fixture.transport.playVolumes.last, Float(0.65))
    }

    @MainActor
    func testThreeCompletionsFinishAndReplayRestartsFromTheBeginning() async throws {
        let fixture = PlaybackCompletionFixture(volume: 0.17)
        defer { fixture.close() }
        let episodes = (1...4).map(playbackTestEpisode)
        await start(episodes[0], in: fixture)
        try await finishAndAdvance(in: fixture, episodes: episodes)
        try await finishAndAdvance(in: fixture, episodes: episodes)
        let thirdItem = try XCTUnwrap(fixture.transport.currentItem)
        await endPlayback(thirdItem, in: fixture)
        await completeEpisodeReset(fixture.progressStore, at: 2)
        await waitUntil { if case .finished = fixture.manager.videoState { return true }; return false }

        XCTAssertEqual(fixture.library.loadRequests.count, 2, "The third completion must stop before querying a fourth episode")
        XCTAssertEqual(fixture.manager.playHistory.map(\.id), episodes.prefix(3).map(\.id))
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
        XCTAssertTrue(fixture.manager.isPlaybackPresented)
        XCTAssertNil(fixture.transport.currentItem)
        guard case .finished = fixture.manager.videoState else {
            return XCTFail("Three completions without user activity did not reach the finished screen")
        }

        let lookupsBeforeReplay = fixture.progressStore.loadRequests.count
        let playsBeforeReplay = fixture.transport.playVolumes.count
        fixture.manager.onReplayRequest()
        await waitUntil { fixture.manager.playback.mediaState == .ready }
        // Preserve the existing replay selection: second history entry when one
        // is available, otherwise the first completed episode.
        await assertPlaying(episodes[1], in: fixture)
        XCTAssertNotNil(fixture.transport.currentItem)
        XCTAssertEqual(fixture.manager.playback.positionFraction, 0)
        XCTAssertEqual(fixture.progressStore.loadRequests.count, lookupsBeforeReplay)
        XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeReplay + 1)
        XCTAssertEqual(fixture.transport.playVolumes.last, Float(0.17))
        XCTAssertTrue(fixture.manager.playHistory.isEmpty)
        XCTAssertEqual(fixture.manager.numberOfEpisodesAutoPlayed, 0)
    }

    @MainActor
    func testAnEndQueuedBeforeANewSeekCannotCancelOrCompleteThatSeek() async throws {
        for endArrivesAfterSeek in [false, true] {
            let fixture = PlaybackCompletionFixture()
            defer { fixture.close() }
            let episode = playbackTestEpisode(1)
            await start(episode, in: fixture)
            let item = try XCTUnwrap(fixture.transport.currentItem)
            let obsoleteEnd = try XCTUnwrap(fixture.transport.endObservations.last).handler
            fixture.transport.emitDuration(200)
            await waitUntil { fixture.manager.playback.duration == 200 }

            fixture.manager.playback.beginSeeking()
            fixture.manager.playback.positionFraction = 0.2
            await submitPlaybackSeek(fixture.manager.playback, fixture.transport)
            let playsBeforeCompletion = fixture.transport.playVolumes.count
            if !endArrivesAfterSeek {
                obsoleteEnd()
                XCTAssertTrue(fixture.manager.playback.isSeeking)
                XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeCompletion)
                XCTAssertTrue(fixture.progressStore.resetRequests.isEmpty)
            }
            await completePlaybackSeek(fixture.manager.playback, fixture.transport, at: 0, finished: true)
            if endArrivesAfterSeek { obsoleteEnd() }

            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeCompletion + 1)
            XCTAssertTrue(fixture.transport.currentItem === item)
            XCTAssertFalse(fixture.manager.playback.isPaused)
            XCTAssertTrue(fixture.progressStore.resetRequests.isEmpty)
            await assertPlaying(episode, in: fixture)

            // Playback after the seek must still observe the actual end.
            await endPlayback(item, in: fixture)
            XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        }
    }

    @MainActor
    func testCurrentEndDuringUserOrRestorationSeekCompletesAndRejectsItsLateResume() async throws {
        for restoringPosition in [false, true] {
            let fixture = PlaybackCompletionFixture()
            defer { fixture.close() }
            let episode = playbackTestEpisode(1)
            if restoringPosition {
                fixture.manager.startPlayback(episode)
                await completeSavedPosition(fixture.progressStore, at: 0, with: .success(200))
                await waitUntil { fixture.transport.seeks.count == 1 }
            } else {
                await start(episode, in: fixture)
                fixture.transport.emitDuration(200)
                await waitUntil { fixture.manager.playback.duration == 200 }
                fixture.manager.playback.beginSeeking()
                fixture.manager.playback.positionFraction = 1
                await submitPlaybackSeek(fixture.manager.playback, fixture.transport)
            }
            let item = try XCTUnwrap(fixture.transport.currentItem)
            let playsBeforeEnd = fixture.transport.playVolumes.count

            await endPlayback(item, in: fixture)
            XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
            XCTAssertEqual(fixture.manager.playHistory.map(\.id), [episode.id])
            XCTAssertTrue(fixture.manager.playback.isPaused)
            await completePlaybackSeek(fixture.manager.playback, fixture.transport, at: 0, finished: true)
            XCTAssertEqual(fixture.transport.playVolumes.count, playsBeforeEnd)
            XCTAssertEqual(fixture.progressStore.resetRequests.count, 1)
        }
    }

    @MainActor
    func testNativeEndObservationFiltersByItemAndStopsAfterCancellation() async {
        let transport = AVPlaybackPlayer()
        let item = AVPlayerItem(url: playbackTestEpisode(1).localUrl)
        let otherItem = AVPlayerItem(url: playbackTestEpisode(2).localUrl)
        let events = transport.endEvents(of: item)
        var ends = 0
        let consumer = Task {
            for await _ in events {
                guard !Task.isCancelled else { return }
                ends += 1
            }
        }
        defer { consumer.cancel() }

        // Register before posting. The matching event is buffered even if the
        // consumer has not yet begun iterating; the other item is filtered out.
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: otherItem)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        await waitUntil { ends == 1 }
        consumer.cancel()
        await consumer.value
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        XCTAssertEqual(ends, 1)
    }

    private enum PendingAutoplayResult: CaseIterable, Equatable {
        case reset, querySuccess, queryFailure
    }

    @MainActor
    private func start(_ episode: TelevisionEpisode, in fixture: PlaybackCompletionFixture, file: StaticString = #filePath, line: UInt = #line) async {
        let lookup = fixture.progressStore.loadRequests.count
        fixture.manager.startPlayback(episode)
        await completeSavedPosition(fixture.progressStore, at: lookup, with: .success(nil), file: file, line: line)
        await waitUntil(file: file, line: line) { fixture.manager.playback.mediaState == .ready }
    }

    @MainActor
    private func finishAndAdvance(in fixture: PlaybackCompletionFixture, episodes: [TelevisionEpisode], file: StaticString = #filePath, line: UInt = #line) async throws {
        let reset = fixture.progressStore.resetRequests.count
        let query = fixture.library.loadRequests.count
        let lookup = fixture.progressStore.loadRequests.count
        let item = try XCTUnwrap(fixture.transport.currentItem, file: file, line: line)
        await endPlayback(item, in: fixture)
        await completeEpisodeReset(fixture.progressStore, at: reset, file: file, line: line)
        await completeEpisodeQuery(fixture.library, at: query, with: .success(episodes), file: file, line: line)
        await completeSavedPosition(fixture.progressStore, at: lookup, with: .success(nil), file: file, line: line)
        await waitUntil(file: file, line: line) { fixture.manager.playback.mediaState == .ready }
    }

    @MainActor
    private func endPlayback(_ item: AVPlayerItem, in fixture: PlaybackCompletionFixture,
                             file: StaticString = #filePath, line: UInt = #line) async {
        let resetCount = fixture.progressStore.resetRequests.count
        fixture.transport.emitEnd(for: item)
        await waitUntil(file: file, line: line) { fixture.progressStore.resetRequests.count == resetCount + 1 }
        await waitUntil(file: file, line: line) {
            if case .loading = fixture.manager.videoState { return true }
            return false
        }
    }

    @MainActor
    private func assertPlaying(_ episode: TelevisionEpisode, in fixture: PlaybackCompletionFixture, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil(file: file, line: line) {
            guard case let .playingTelevisionEpisode(selected) = fixture.manager.videoState else { return false }
            return selected.id == episode.id && fixture.manager.playback.mediaState == .ready
        }
        guard case let .playingTelevisionEpisode(selected) = fixture.manager.videoState else {
            return XCTFail("Expected a playing episode", file: file, line: line)
        }
        XCTAssertEqual(selected.id, episode.id, file: file, line: line)
        XCTAssertEqual(fixture.manager.playback.episode?.id, episode.id, file: file, line: line)
    }

    @MainActor
    private func assertLoading(in fixture: PlaybackCompletionFixture, file: StaticString = #filePath, line: UInt = #line) {
        guard case .loading = fixture.manager.videoState else {
            return XCTFail("Expected the dismissed player's loading state", file: file, line: line)
        }
    }
}
