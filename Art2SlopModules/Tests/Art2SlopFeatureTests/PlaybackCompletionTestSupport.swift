import AVFoundation
import Foundation
@testable import Art2SlopFeature

@MainActor
final class TestEpisodePlaybackLibrary: EpisodePlaybackLibrary {
    struct LoadRequest {
        var completion: CheckedContinuation<[TelevisionEpisode], Error>?
        var hasReturned = false
    }

    private(set) var loadRequests: [LoadRequest] = []
    private var isFinishing = false
    /// Plain files load immediately, unlike the episode requests above.
    var mediaFiles: [TelevisionMediaFile] = []
    private(set) var mediaFileLoads = 0

    func loadMediaFiles() async throws -> [TelevisionMediaFile] {
        mediaFileLoads += 1
        return mediaFiles
    }

    func loadEpisodes() async throws -> [TelevisionEpisode] {
        try Task.checkCancellation()
        guard !isFinishing else { throw CancellationError() }
        let index = loadRequests.count
        defer { loadRequests[index].hasReturned = true }
        return try await withCheckedThrowingContinuation { continuation in
            loadRequests.append(LoadRequest(completion: continuation))
        }
    }

    @discardableResult
    func completeLoad(at index: Int, with result: Result<[TelevisionEpisode], Error>) -> Bool {
        guard loadRequests.indices.contains(index), let completion = loadRequests[index].completion else { return false }
        loadRequests[index].completion = nil
        completion.resume(with: result)
        return true
    }

    func finishPendingWork() {
        isFinishing = true
        for index in loadRequests.indices { _ = completeLoad(at: index, with: .failure(CancellationError())) }
    }
}

/// No access to the device audio session from completion/autoplay tests.
@MainActor
final class CompletionTestAudioSession: PlaybackAudioSession {
    private(set) var activationCount = 0
    private(set) var deactivationCount = 0
    private(set) var configurationResetCount = 0

    func resetConfiguration() throws { configurationResetCount += 1 }
    func activate() throws { activationCount += 1 }
    func deactivate() throws { deactivationCount += 1 }
}

@MainActor
final class PlaybackCompletionFixture {
    let defaults: PlaybackTestDefaults
    let transport: TestPlaybackPlayer
    let progressStore: TestPlaybackProgressStore
    let library: TestEpisodePlaybackLibrary
    let audioSession: CompletionTestAudioSession
    let manager: AppManager

    init(volume: Double = 0.5) {
        let defaults = PlaybackTestDefaults(volume: volume)
        let transport = TestPlaybackPlayer()
        let progressStore = TestPlaybackProgressStore()
        progressStore.holdsResets = true
        let library = TestEpisodePlaybackLibrary()
        let audioSession = CompletionTestAudioSession()
        // Library and progress operations are injected, so this in-memory
        // library is never read and no application documents are accessed.
        let dataManager = DataManager(fileManager: .default, container: makeTestLibraryContainer())
        self.defaults = defaults
        self.transport = transport
        self.progressStore = progressStore
        self.library = library
        self.audioSession = audioSession
        self.manager = AppManager(
            dataManager: dataManager,
            userDefaults: defaults.userDefaults,
            transport: transport,
            progressStore: progressStore,
            audioSession: audioSession,
            episodeLibrary: library
        )
    }

    func close() {
        manager.stopPlayback()
        transport.finishPendingWork()
        progressStore.finishPendingWork()
        library.finishPendingWork()
        defaults.close()
    }
}
