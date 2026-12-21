import Foundation

@MainActor
protocol PlaybackProgressStore: AnyObject {
    func loadPosition(for episode: TelevisionEpisode) async throws -> Double?
    func savePosition(_ seconds: Double, for episode: TelevisionEpisode) async throws
    func resetPosition(for episode: TelevisionEpisode) async throws
    func selectEpisode(_ episode: TelevisionEpisode) async throws
    func loadPosition(for file: TelevisionMediaFile) async throws -> Double?
    func savePosition(_ seconds: Double, for file: TelevisionMediaFile) async throws
    func resetPosition(for file: TelevisionMediaFile) async throws
}

extension PlaybackProgressStore {
    // A store without plain-file support plays files from the beginning.
    func loadPosition(for file: TelevisionMediaFile) async throws -> Double? { nil }
    func savePosition(_ seconds: Double, for file: TelevisionMediaFile) async throws {}
    func resetPosition(for file: TelevisionMediaFile) async throws {}

    func loadPosition(for media: PlaybackMedia) async throws -> Double? {
        switch media {
        case let .episode(episode): return try await loadPosition(for: episode)
        case let .file(file): return try await loadPosition(for: file)
        }
    }

    func savePosition(_ seconds: Double, for media: PlaybackMedia) async throws {
        switch media {
        case let .episode(episode): try await savePosition(seconds, for: episode)
        case let .file(file): try await savePosition(seconds, for: file)
        }
    }

    func resetPosition(for media: PlaybackMedia) async throws {
        switch media {
        case let .episode(episode): try await resetPosition(for: episode)
        case let .file(file): try await resetPosition(for: file)
        }
    }

    /// Only an episode becomes its series' current episode.
    func select(_ media: PlaybackMedia) async throws {
        guard case let .episode(episode) = media else { return }
        try await selectEpisode(episode)
    }
}

@MainActor
final class DataManagerPlaybackProgressStore: PlaybackProgressStore {
    private let dataManager: DataManager

    init(dataManager: DataManager) { self.dataManager = dataManager }

    func loadPosition(for episode: TelevisionEpisode) async throws -> Double? {
        try await dataManager.getTimeWatched(for: episode)
    }

    func savePosition(_ seconds: Double, for episode: TelevisionEpisode) async throws {
        try await dataManager.update(episode, newTimeWatched: seconds)
    }

    func selectEpisode(_ episode: TelevisionEpisode) async throws {
        try await dataManager.updateTelevisionSeries(toCurrentTelevisionEpisode: episode)
    }

    func resetPosition(for episode: TelevisionEpisode) async throws {
        try await dataManager.update(episode, newTimeWatched: 0)
    }

    func loadPosition(for file: TelevisionMediaFile) async throws -> Double? {
        try await dataManager.getTimeWatched(for: file)
    }

    func savePosition(_ seconds: Double, for file: TelevisionMediaFile) async throws {
        try await dataManager.update(file, newTimeWatched: seconds)
    }

    func resetPosition(for file: TelevisionMediaFile) async throws {
        try await dataManager.update(file, newTimeWatched: 0)
    }
}
