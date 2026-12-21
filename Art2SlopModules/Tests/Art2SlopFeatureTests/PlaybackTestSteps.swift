import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

/// Test commands wait for the operation they intend to exercise, rather than
/// relying on synchronous delivery from an AsyncStream or continuation.
@MainActor
func startReadyPlayback(
    _ fixture: PlaybackTestFixture,
    episode: TelevisionEpisode = playbackTestEpisode(1),
    duration: Double? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    fixture.model.load(episode, resumeFromSavedPosition: false)
    await waitUntil(file: file, line: line) { fixture.model.mediaState == .ready }
    if let duration {
        fixture.transport.emitDuration(duration)
        await waitUntil(file: file, line: line) { fixture.model.duration == duration }
    }
}

@MainActor
func resetMediaServices(
    _ transport: TestPlaybackPlayer,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let previousRebuilds = transport.rebuildCount
    transport.emitMediaServicesReset()
    await waitUntil(file: file, line: line) { transport.rebuildCount == previousRebuilds + 1 }
}

@MainActor
func submitPlaybackSeek(
    _ model: PlaybackModel,
    _ transport: TestPlaybackPlayer,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let count = transport.seeks.count
    model.endSeeking()
    guard model.isSeeking else { return }
    await waitUntil(file: file, line: line) { transport.seeks.count > count }
}

@MainActor
func completePlaybackSeek(
    _ model: PlaybackModel,
    _ transport: TestPlaybackPlayer,
    at index: Int,
    finished: Bool,
    resolvedTime: CMTime? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    guard await waitUntil(file: file, line: line, { transport.seeks.indices.contains(index) }) else { return }
    let wasCancelled = transport.seeks[index].cancellationRequested
    XCTAssertTrue(transport.completeSeek(at: index, finished: finished, resolvedTime: resolvedTime), file: file, line: line)
    await waitUntil(file: file, line: line) { transport.seeks[index].hasReturned }
    if !wasCancelled {
        await waitUntil(file: file, line: line) { !model.isSeeking && !model.isPreparing }
    }
}

@MainActor
func completeSavedPosition(
    _ store: TestPlaybackProgressStore,
    at index: Int,
    with result: Result<Double?, Error>,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    guard await waitUntil(file: file, line: line, { store.loadRequests.indices.contains(index) }) else { return }
    XCTAssertTrue(store.completeLoad(at: index, with: result), file: file, line: line)
    await waitUntil(file: file, line: line) { store.loadRequests[index].hasReturned }
}

@MainActor
func completeEpisodeQuery(
    _ library: TestEpisodePlaybackLibrary,
    at index: Int,
    with result: Result<[TelevisionEpisode], Error>,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    guard await waitUntil(file: file, line: line, { library.loadRequests.indices.contains(index) }) else { return }
    XCTAssertTrue(library.completeLoad(at: index, with: result), file: file, line: line)
    await waitUntil(file: file, line: line) { library.loadRequests[index].hasReturned }
}

@MainActor
func completeEpisodeReset(
    _ store: TestPlaybackProgressStore,
    at index: Int,
    with result: Result<Void, Error> = .success(()),
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    guard await waitUntil(file: file, line: line, { store.resetRequests.indices.contains(index) }) else { return }
    XCTAssertTrue(store.completeReset(at: index, with: result), file: file, line: line)
    await waitUntil(file: file, line: line) { store.resetRequests[index].hasReturned }
}

@MainActor
final class PlaybackEventRecorder {
    private(set) var endedEpisodes: [URL] = []
    /// Reported playing time, in order: the item and its seconds.
    private(set) var played: [(id: URL, seconds: Double)] = []
    private var task: Task<Void, Never>?

    init(_ model: PlaybackModel) {
        let events = model.events()
        task = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                switch event {
                case let .ended(episode, session: _):
                    self.endedEpisodes.append(episode.id)
                case let .played(media, seconds):
                    self.played.append((media.id, seconds))
                case .recoveryRequired, .playPause:
                    break
                }
            }
        }
    }

    deinit { task?.cancel() }
}
