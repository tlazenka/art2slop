import Foundation
import Art2SlopCore
import SwiftData
import Art2SlopSharing
import Art2SlopModel

/// The library's main-actor entry point. The object graph lives in SwiftData
/// on TelevisionLibraryStore's actor, and every call returns values rather
/// than models. Directory scans and JSON decoding run there, off the UI actor.
@MainActor
final class DataManager {
    enum Error: LocalizedError {
        case errorSaving
        case errorFetching
        case errorInserting

        var errorDescription: String? {
            switch self {
            case .errorSaving: return "The television library could not be saved."
            case .errorFetching: return "The requested episode could not be read from the library."
            case .errorInserting: return "An episode could not be added to the library."
            }
        }
    }

    let fileManager: FileManager
    /// The iTunes/Finder Documents library. Tests supply a temporary folder.
    let documentsDirectory: URL?
    /// Where probes save frames from videos: Caches, since a frame the system
    /// clears is made again by the next probe.
    let artworkDirectory: URL?
    private let libraryTask: Task<TelevisionLibraryStore, Never>

    init(fileManager: FileManager, container: ModelContainer, documentsDirectory: URL? = nil, artworkDirectory: URL? = nil) {
        self.fileManager = fileManager
        self.documentsDirectory = documentsDirectory ?? fileManager.documentDirectoryUrl
        self.artworkDirectory = artworkDirectory ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TelevisionArtwork", isDirectory: true)
        // A model actor made on the main thread can do its work there, so
        // make it off the main actor to keep library work off the UI.
        libraryTask = Task.detached { TelevisionLibraryStore(modelContainer: container) }
    }

    /// The actor that owns the library's object graph.
    var library: TelevisionLibraryStore {
        get async { await libraryTask.value }
    }

    func getTelevisionEpisodes() async throws -> [TelevisionEpisode] {
        try Task.checkCancellation()
        guard let directory = documentsDirectory else { return [] }
        let episodes = try await library.scanEpisodes(
            in: directory, fileManager: fileManager, artworkDirectory: artworkDirectory
        )
        try Task.checkCancellation()
        return episodes
    }

    /// Videos and audio that are not episodes, by title. Each gets a record
    /// the first time it is seen, which keeps its playback position.
    func getMediaFiles() async throws -> [TelevisionMediaFile] {
        try Task.checkCancellation()
        guard let directory = documentsDirectory else { return [] }
        let files = try await library.scanMediaFiles(
            in: directory, fileManager: fileManager, artworkDirectory: artworkDirectory
        )
        try Task.checkCancellation()
        return files
    }

    /// Probes, one at a time, the files that scans left pending and records
    /// what AVFoundation found. A file modified within `settleInterval` is left
    /// for a later pass, since something may still be writing it.
    func probePendingMedia(
        using prober: any TelevisionMediaProbing,
        settleInterval: TimeInterval = TelevisionProbePass.settleInterval,
        now: Date = Date()
    ) async throws -> TelevisionProbePass {
        try Task.checkCancellation()
        guard let directory = documentsDirectory else { return TelevisionProbePass() }
        let requests = try await library.pendingProbes(in: directory)
        var pass = TelevisionProbePass()
        for request in requests {
            try Task.checkCancellation()
            if let modified = TelevisionFileAttributes(of: request.url).contentModifiedAt,
               now.timeIntervalSince(modified) < settleInterval {
                pass.isWaiting = true
                continue
            }
            // A finished probe is recorded even if the refresh moved on.
            let result = await prober.probe(request.url)
            if try await library.recordProbe(result, for: request) { pass.recorded = true }
        }
        return pass
    }

    /// A position for a file the library has not recorded yet is simply unknown.
    func getTimeWatched(for file: TelevisionMediaFile) async throws -> Double? {
        try Task.checkCancellation()
        let position = try await library.timeWatched(for: file)
        try Task.checkCancellation()
        return position
    }

    func update(_ file: TelevisionMediaFile, newTimeWatched seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        try await library.setTimeWatched(seconds, for: file)
    }

    func update(_ episode: TelevisionEpisode, newTimeWatched seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        try await library.setTimeWatched(seconds, for: episode)
    }

    /// Throws `Error.errorFetching` for an episode the library has not recorded.
    func getTimeWatched(for episode: TelevisionEpisode) async throws -> Double? {
        try Task.checkCancellation()
        let position = try await library.timeWatched(for: episode)
        try Task.checkCancellation()
        return position
    }

    /// The library as the value types the generated screens show, with only
    /// the episodes in `playable`.
    func getLibraryValues(playable: Set<URL>) async throws -> [Series] {
        try Task.checkCancellation()
        let values = try await library.seriesValues(playable: playable)
        try Task.checkCancellation()
        return values
    }

    func updateTelevisionSeries(toCurrentTelevisionEpisode episode: TelevisionEpisode) async throws {
        try Task.checkCancellation()
        try await library.selectCurrentEpisode(episode)
    }

    /// The series of `episodes` and `episodes` with the details written from
    /// their transcripts. There is no other metadata: nothing is looked up.
    func getTelevisionEpisodeDetails(from episodes: [TelevisionEpisode]) async throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        try Task.checkCancellation()
        let result = try await library.storedDetails(for: episodes)
        try Task.checkCancellation()
        return result
    }

    /// Copies details from Art2SlopCore's store onto the library's
    /// episodes. True when anything changed.
    func applyDerivedDetails(_ details: [StoredMediaDetails]) async throws -> Bool {
        guard let directory = documentsDirectory else { return false }
        return try await library.applyDerivedDetails(details, in: directory)
    }
}
