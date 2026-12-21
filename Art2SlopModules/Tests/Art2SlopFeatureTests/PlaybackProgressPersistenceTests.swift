import Foundation
import SwiftData
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

final class PlaybackProgressPersistenceTests: XCTestCase {
    @MainActor
    func testSavedPositionReturnsAValueSnapshotFromTheLibraryActor() async throws {
        let fixture = try ProgressPersistenceFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        try fixture.insert(episode, position: 42.25)

        let received = try await fixture.store.loadPosition(for: episode)
        XCTAssertTrue(Thread.isMainThread)
        try await fixture.dataManager.update(episode, newTimeWatched: 600.75)

        // The async result is a scalar snapshot, never a model to read later.
        XCTAssertEqual(received, 42.25)
        let latest = try await fixture.store.loadPosition(for: episode)
        XCTAssertEqual(latest, 600.75)
    }

    @MainActor
    func testMissingEpisodeThrowsTheExistingFetchErrorOnTheUIActor() async throws {
        let fixture = try ProgressPersistenceFixture()
        defer { fixture.close() }

        do {
            _ = try await fixture.store.loadPosition(for: playbackTestEpisode(99))
            XCTFail("A missing episode must not look like a saved zero position")
        } catch let error as DataManager.Error {
            guard case .errorFetching = error else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertTrue(Thread.isMainThread)
        }
    }

    @MainActor
    func testAwaitedSelectionAndWritesAreVisibleToTheNextSnapshot() async throws {
        let fixture = try ProgressPersistenceFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        try fixture.insert(episode, position: 10)

        try await fixture.store.selectEpisode(episode)
        try await fixture.store.savePosition(41.25, for: episode)
        try await fixture.store.resetPosition(for: episode)
        let position = try await fixture.store.loadPosition(for: episode)
        XCTAssertEqual(position, 0, "An awaited reset must not be overtaken by an earlier checkpoint")

        let snapshot = try await fixture.dataManager.library.seriesSnapshot(named: episode.seriesName)
        let series = try XCTUnwrap(snapshot)
        XCTAssertEqual(series.currentEpisode?.id, episode.id)
        XCTAssertEqual(series.currentEpisode?.timeWatched, 0)
    }

    @MainActor
    func testCancellationBeforeSubmittingAWritePreservesTheSavedPosition() async throws {
        let fixture = try ProgressPersistenceFixture()
        defer { fixture.close() }
        let episode = playbackTestEpisode(1)
        try fixture.insert(episode, position: 42.25)
        let store = fixture.store
        let write = Task { try await store.savePosition(999, for: episode) }
        // This task cannot enter the main-actor store before this test yields.
        write.cancel()

        do {
            try await write.value
            XCTFail("The canceled write must fail before reaching the library")
        } catch is CancellationError {
            // Expected: already-committed writes are never canceled halfway.
        }
        let position = try await store.loadPosition(for: episode)
        XCTAssertEqual(position, 42.25)
    }
}

/// Uses the package's SwiftData schema in memory, with the real library actor.
/// No application documents, network requests, or native playback are involved.
@MainActor
final class ProgressPersistenceFixture {
    let container: ModelContainer
    let dataManager: DataManager
    let store: DataManagerPlaybackProgressStore

    init() throws {
        let container = try TelevisionLibraryStore.makeContainer(at: nil)
        let dataManager = DataManager(fileManager: .default, container: container)
        self.container = container
        self.dataManager = dataManager
        self.store = DataManagerPlaybackProgressStore(dataManager: dataManager)
    }

    /// Records an episode through a separate context, before the library
    /// actor has read it, as an earlier scan would have.
    func insert(_ episode: TelevisionEpisode, position: Double, details: LibraryEpisodeDetails? = nil) throws {
        let context = ModelContext(container)
        let record = LibraryEpisode(episode)
        record.timeWatched = position
        context.insert(record)
        if let details {
            context.insert(details)
            record.details = details
        }
        try context.save()
    }

    func close() {}
}
