import Foundation

@MainActor
protocol TelevisionMetadataProviding: AnyObject {
    func loadDetails(for episodes: [TelevisionEpisode]) async throws -> ([TelevisionSeries], [TelevisionEpisode])
}

/// Series and the details written from each episode's transcript.
@MainActor
final class DataManagerTelevisionMetadataProvider: TelevisionMetadataProviding {
    private let dataManager: DataManager

    init(dataManager: DataManager) {
        self.dataManager = dataManager
    }

    func loadDetails(for episodes: [TelevisionEpisode]) async throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        try await dataManager.getTelevisionEpisodeDetails(from: episodes)
    }
}
