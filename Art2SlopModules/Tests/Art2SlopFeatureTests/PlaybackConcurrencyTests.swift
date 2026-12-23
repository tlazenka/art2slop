import AVFoundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackConcurrencyTests: XCTestCase {
    @MainActor
    func testCompletionResetWaitsForOlderCheckpointAndSurvivesStop() async throws {
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let player = TestPlaybackPlayer()
        let store = SuspendedProgressStore()
        let model = PlaybackModel(volumeSettings: PlaybackVolumeSettings(userDefaults: defaults.userDefaults),
                                  transport: player, progressStore: store, audioSession: TestPlaybackAudioSession())
        defer { model.stop(); player.finishPendingWork(); store.finishPendingWork() }
        model.load(playbackTestEpisode(1), resumeFromSavedPosition: false)
        await waitUntil { model.mediaState == .ready }
        let item = try XCTUnwrap(player.currentItem)
        player.emitTime(195, every: 5)
        await waitUntil { store.pendingSave != nil }
        player.emitEnd(for: item)
        await waitUntil { model.isPaused && player.activeItemObservationCount == 0 }
        model.stop()
        XCTAssertEqual(store.operations, ["save-start"], "Reset must wait for the older write, even after dismissal")

        store.completeSave()
        await model.flushProgressWrites()

        XCTAssertEqual(store.operations, ["save-start", "save-finish", "reset"])
        XCTAssertEqual(store.position, 0, "An older checkpoint cannot finish after and undo the completed-episode reset")
    }

    @MainActor
    func testReleasingOwnerCancelsItsObservationTasks() async {
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let player = TestPlaybackPlayer()
        let store = TestPlaybackProgressStore()
        var model: PlaybackModel? = PlaybackModel(
            volumeSettings: PlaybackVolumeSettings(userDefaults: defaults.userDefaults),
            transport: player, progressStore: store, audioSession: TestPlaybackAudioSession()
        )
        weak var released = model
        model?.load(playbackTestEpisode(1), resumeFromSavedPosition: false)
        await waitUntil { model?.mediaState == .ready }
        model = nil
        // Item and transport streams can finish cancellation in either order.
        await waitUntil {
            released == nil && player.activeItemObservationCount == 0
                && player.playerStatusObservations.allSatisfy { $0.state.isCancelled }
                && player.statusObservations.allSatisfy { $0.state.isCancelled }
                && player.mediaServicesResetObservations.allSatisfy { $0.state.isCancelled }
        }
        player.finishPendingWork()
        store.finishPendingWork()
    }
}

@MainActor
private final class SuspendedProgressStore: PlaybackProgressStore {
    private(set) var operations: [String] = []
    private(set) var position = 0.0
    private(set) var pendingSave: CheckedContinuation<Void, Error>?

    func loadPosition(for episode: TelevisionEpisode) async throws -> Double? { position }
    func selectEpisode(_ episode: TelevisionEpisode) async throws {}
    func savePosition(_ seconds: Double, for episode: TelevisionEpisode) async throws {
        operations.append("save-start")
        try await withCheckedThrowingContinuation { pendingSave = $0 }
        position = seconds
        operations.append("save-finish")
    }
    func resetPosition(for episode: TelevisionEpisode) async throws {
        position = 0
        operations.append("reset")
    }
    func completeSave() {
        let continuation = pendingSave
        pendingSave = nil
        continuation?.resume()
    }
    func finishPendingWork() {
        let continuation = pendingSave
        pendingSave = nil
        continuation?.resume(throwing: CancellationError())
    }
}
