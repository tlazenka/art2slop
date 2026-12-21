import Foundation

/// The asynchronous library operations needed to advance a playback session.
@MainActor
protocol EpisodePlaybackLibrary: AnyObject {
    func loadEpisodes() async throws -> [TelevisionEpisode]
    func loadMediaFiles() async throws -> [TelevisionMediaFile]
}

extension EpisodePlaybackLibrary {
    // A library without plain files lists none.
    func loadMediaFiles() async throws -> [TelevisionMediaFile] { [] }
}

@MainActor
final class DataManagerEpisodePlaybackLibrary: EpisodePlaybackLibrary {
    private let dataManager: DataManager

    init(dataManager: DataManager) { self.dataManager = dataManager }

    func loadEpisodes() async throws -> [TelevisionEpisode] {
        try await dataManager.getTelevisionEpisodes()
    }

    func loadMediaFiles() async throws -> [TelevisionMediaFile] {
        try await dataManager.getMediaFiles()
    }
}
