import Foundation
import SwiftData
import Art2SlopCore
import Art2SlopSharing
import Art2SlopModel

/// The library's object graph. Its models never leave this actor: callers get
/// TelevisionEpisode, TelevisionSeries and TelevisionMediaFile values. Each
/// change is one transaction, saved or rolled back as a whole, so there is
/// nothing left to save when the app goes to the background.
@ModelActor
actor TelevisionLibraryStore {
    /// The models generated from Art2SlopDefinitions/Definitions/library.schema.json.
    static let schema = Schema(LibraryModels.all)

    /// A store at `url`, or in memory when `url` is nil (tests and previews).
    /// No schema compatibility is kept: a store that cannot be opened, such
    /// as one from another schema, is replaced, and the next scan records the
    /// library again from Documents. The earlier Core Data store is not read.
    static func makeContainer(at url: URL?) throws -> ModelContainer {
        guard let url else {
            return try ModelContainer(for: schema, configurations: [
                ModelConfiguration("TelevisionLibrary", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none),
            ])
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuration = ModelConfiguration("TelevisionLibrary", schema: schema, url: url, cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            for suffix in ["", "-shm", "-wal"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
            return try ModelContainer(for: schema, configurations: [configuration])
        }
    }

    // MARK: Scans

    /// Episode-named videos in `directory`, by filename, each with its saved
    /// position and what its last probe found. Every new episode gets a record,
    /// pending a probe, and joins its series. A changed file is probed again,
    /// and artwork moves to `artworkDirectory`.
    func scanEpisodes(in directory: URL, fileManager: FileManager, artworkDirectory: URL? = nil) throws -> [TelevisionEpisode] {
        let local = fileManager.allVideoData(at: directory)
            .sorted { $0.localUrl.lastPathComponent < $1.localUrl.lastPathComponent }
        return try transaction {
            // Records made by this scan, so a second file of a new series or
            // episode finds the first one without fetching unsaved changes.
            var newSeries: [String: LibrarySeries] = [:]
            var newEpisodes: [String: LibraryEpisode] = [:]
            var scannedSeries: [String: LibrarySeries] = [:]
            var result: [TelevisionEpisode] = []
            for var episode in local {
                let identity = LibraryEpisode.identity(of: episode)
                let stored: LibraryEpisode
                if let existing = try newEpisodes[identity] ?? episodeRecord(for: episode) {
                    episode.timeWatched = existing.timeWatched
                    // A Finder/iTunes replacement may change the file URL
                    // without changing the series/season/episode identity.
                    existing.localUrl = episode.localUrl
                    existing.refreshProbe(
                        attributes: TelevisionFileAttributes(of: episode.localUrl), artworkDirectory: artworkDirectory
                    )
                    stored = existing
                } else {
                    stored = LibraryEpisode(episode)
                    modelContext.insert(stored)
                    newEpisodes[identity] = stored
                    let key = LibrarySeries.key(for: episode.seriesName)
                    let series = try newSeries[key] ?? seriesRecord(named: episode.seriesName)
                    newSeries[key] = series
                    stored.series = series
                }
                episode.probe = stored.probe
                if let series = stored.series { scannedSeries[series.key] = series }
                result.append(episode)
            }
            for series in scannedSeries.values where series.artworkUrl != series.earliestArtwork {
                series.artworkUrl = series.earliestArtwork
            }
            return result
        }
    }

    /// Videos and audio that are not episodes, by title. Each gets a record
    /// the first time it is seen, which keeps its playback position and what
    /// its probe found. A changed file is probed again.
    func scanMediaFiles(in directory: URL, fileManager: FileManager, artworkDirectory: URL? = nil) throws -> [TelevisionMediaFile] {
        let local = fileManager.allMediaFiles(at: directory).compactMap { TelevisionMediaFile(at: $0) }
        let files = try transaction {
            var result: [TelevisionMediaFile] = []
            for var file in local {
                if let stored = try mediaFileRecord(named: file.filename) {
                    file.timeWatched = stored.timeWatched
                    file.addedAt = stored.addedAt
                    stored.refreshProbe(
                        attributes: TelevisionFileAttributes(of: file.localUrl), artworkDirectory: artworkDirectory
                    )
                    file.probe = stored.probe
                } else {
                    let record = LibraryMediaFile(file)
                    modelContext.insert(record)
                    file.addedAt = record.addedAt
                }
                result.append(file)
            }
            return result
        }
        return files.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.filename < $1.filename : order == .orderedAscending
        }
    }

    // MARK: Probes

    /// The files scans left pending that are still there, episodes first. A
    /// plain file is found in `directory` by its name.
    func pendingProbes(in directory: URL) throws -> [TelevisionProbeRequest] {
        let pending = TelevisionProbeStatus.pending.rawValue
        let episodes = try modelContext.fetch(FetchDescriptor<LibraryEpisode>(
            predicate: #Predicate { $0.probeStatus == pending }, sortBy: [SortDescriptor(\.identity)]
        ))
        let files = try modelContext.fetch(FetchDescriptor<LibraryMediaFile>(
            predicate: #Predicate { $0.probeStatus == pending }, sortBy: [SortDescriptor(\.filename)]
        ))
        let fileManager = FileManager.default
        let episodeRequests = episodes.compactMap { record -> TelevisionProbeRequest? in
            guard fileManager.fileExists(atPath: record.localUrl.path) else { return nil }
            return TelevisionProbeRequest(item: .episode(identity: record.identity), url: record.localUrl)
        }
        let fileRequests = files.compactMap { record -> TelevisionProbeRequest? in
            let url = directory.appendingPathComponent(record.filename)
            guard fileManager.fileExists(atPath: url.path) else { return nil }
            return TelevisionProbeRequest(item: .file(filename: record.filename), url: url)
        }
        return episodeRequests + fileRequests
    }

    /// Records what a probe found, and removes the frame it replaces. A record
    /// that is gone or no longer pending is left alone, and the probe's frame
    /// removed. An episode's series takes its earliest episode's frame. False
    /// when nothing was recorded.
    @discardableResult
    func recordProbe(_ result: TelevisionProbeResult, for request: TelevisionProbeRequest) throws -> Bool {
        try transaction {
            let record: (any TelevisionProbedRecord)?
            switch request.item {
            case let .episode(identity): record = try episodeRecord(identity: identity)
            case let .file(filename): record = try mediaFileRecord(named: filename)
            }
            guard let record, record.status == .pending else {
                Self.removeArtwork(result.artworkUrl, keeping: nil)
                return false
            }
            Self.removeArtwork(record.artworkUrl, keeping: result.artworkUrl)
            record.apply(result)
            if let episode = record as? LibraryEpisode, let series = episode.series {
                series.artworkUrl = series.earliestArtwork
            }
            return true
        }
    }

    // MARK: Content

    /// The library's files that are still in `directory`, as the core's scan
    /// statements take them: each path below `directory`, an episode's
    /// identity, and what the last scan and probe found. A path appears once.
    func contentRecords(in directory: URL) throws -> [MediaRecord] {
        let fileManager = FileManager.default
        let episodes = try modelContext.fetch(FetchDescriptor<LibraryEpisode>(sortBy: [SortDescriptor(\.identity)]))
        let files = try modelContext.fetch(FetchDescriptor<LibraryMediaFile>(sortBy: [SortDescriptor(\.filename)]))
        var records: [MediaRecord] = []
        var paths = Set<String>()
        for record in episodes where fileManager.fileExists(atPath: record.localUrl.path) {
            let path = Self.relativePath(of: record.localUrl, in: directory)
            guard paths.insert(path).inserted else { continue }
            let series = record.seriesName.trimmingCharacters(in: .whitespacesAndNewlines)
            records.append(MediaRecord(
                relativePath: path,
                title: Self.title(of: record.localUrl),
                episode: series.isEmpty ? nil : MediaRecord.Episode(
                    seriesName: series, seasonNumber: record.seasonNumber,
                    episodeNumber: record.episodeNumber, key: record.identity
                ),
                fileSizeBytes: Int64(max(record.fileSize ?? 0, 0)),
                contentModified: record.contentModifiedAt ?? Date(timeIntervalSince1970: 0),
                probe: Self.contentProbe(of: record)
            ))
        }
        for record in files {
            let url = directory.appendingPathComponent(record.filename)
            guard fileManager.fileExists(atPath: url.path), paths.insert(record.filename).inserted else { continue }
            records.append(MediaRecord(
                relativePath: record.filename,
                title: Self.title(of: url),
                fileSizeBytes: Int64(max(record.fileSize ?? 0, 0)),
                contentModified: record.contentModifiedAt ?? Date(timeIntervalSince1970: 0),
                probe: Self.contentProbe(of: record)
            ))
        }
        return records
    }

    /// `url`'s path below `directory`, or its name when it is elsewhere.
    static func relativePath(of url: URL, in directory: URL) -> String {
        let base = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }

    /// The file's name without its extension, or with it when that leaves nothing.
    private static func title(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? url.lastPathComponent : name
    }

    /// The probe as the core records it. The app's probe does not look for an
    /// audio track, so that stays unknown until transcription finds out.
    private static func contentProbe(of record: some TelevisionProbedRecord) -> MediaRecord.Probe {
        switch TelevisionProbeStatus(rawValue: record.probeStatus) ?? .pending {
        case .pending:
            return .pending
        case .unsupported:
            return .unsupported
        case .playable:
            let seconds = max(record.duration ?? 0, 0)
            return .playable(durationMilliseconds: Int64((seconds * 1000).rounded()), hasVideo: record.hasVideo, hasAudio: nil)
        }
    }

    /// Frames live in Caches, so one that cannot be removed is only clutter.
    private static func removeArtwork(_ url: URL?, keeping kept: URL?) {
        guard let url, url.isFileURL, url != kept else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Playback progress

    func timeWatched(for episode: TelevisionEpisode) throws -> Double {
        guard let stored = try episodeRecord(for: episode) else { throw DataManager.Error.errorFetching }
        return stored.timeWatched
    }

    func setTimeWatched(_ seconds: Double, for episode: TelevisionEpisode) throws {
        try transaction {
            guard let stored = try episodeRecord(for: episode) else { throw DataManager.Error.errorFetching }
            stored.timeWatched = seconds
        }
    }

    /// Nil for a file the library has not recorded yet.
    func timeWatched(for file: TelevisionMediaFile) throws -> Double? {
        try mediaFileRecord(named: file.filename)?.timeWatched
    }

    func setTimeWatched(_ seconds: Double, for file: TelevisionMediaFile) throws {
        try transaction {
            let stored: LibraryMediaFile
            if let existing = try mediaFileRecord(named: file.filename) {
                stored = existing
            } else {
                stored = LibraryMediaFile(file)
                modelContext.insert(stored)
            }
            stored.timeWatched = seconds
        }
    }

    /// Makes `episode` its series' current episode.
    func selectCurrentEpisode(_ episode: TelevisionEpisode) throws {
        try transaction {
            guard let stored = try episodeRecord(for: episode) else { throw DataManager.Error.errorFetching }
            let series = try seriesRecord(named: episode.seriesName)
            series.currentEpisode = stored
        }
    }

    func seriesSnapshot(named name: String) throws -> TelevisionSeries? {
        try fetchSeries(named: name)?.snapshot
    }

    /// Value copies of each series and its episodes, by series name, for the
    /// generated screens. Only episodes whose file is at one of `playable` are
    /// kept, and a series with none is left out.
    func seriesValues(playable: Set<URL>) throws -> [Series] {
        let descriptor = FetchDescriptor<LibrarySeries>(sortBy: [SortDescriptor(\.seriesName)])
        return try modelContext.fetch(descriptor).compactMap { record in
            var value = record.value
            value.episodes = value.episodes.filter { playable.contains($0.localUrl) }
            return value.episodes.isEmpty ? nil : value
        }
    }

    // MARK: Details

    /// The series of `episodes` and an ordered copy of `episodes`, each with
    /// the title and summary written from its transcript, where there are any.
    func storedDetails(for episodes: [TelevisionEpisode]) throws -> ([TelevisionSeries], [TelevisionEpisode]) {
        let enriched = try episodes.map { episode -> TelevisionEpisode in
            guard let stored = try episodeRecord(for: episode) else { return episode }
            var result = episode
            result.title = stored.details?.title
            result.summary = stored.details?.summary
            return result
        }
        let series = try Set(episodes.map(\.seriesName)).sorted().compactMap { name in
            try fetchSeries(named: name)?.snapshot
        }
        return (series, enriched)
    }

    /// Copies what Art2SlopCore's store wrote from transcripts onto
    /// the episodes at those paths below `directory`, for the screens and
    /// lists: the core keeps the originals. An episode whose details went
    /// stale there loses its copy. True when anything changed.
    @discardableResult
    func applyDerivedDetails(_ details: [StoredMediaDetails], in directory: URL) throws -> Bool {
        try transaction {
            let episodes = try modelContext.fetch(FetchDescriptor<LibraryEpisode>())
            let byPath = Dictionary(
                episodes.map { (Self.relativePath(of: $0.localUrl, in: directory), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var changed = false
            for detail in details {
                guard let episode = byPath[detail.relativePath] else { continue }
                if detail.title == nil && detail.abstract == nil {
                    if let stale = episode.details {
                        episode.details = nil
                        modelContext.delete(stale)
                        changed = true
                    }
                } else if let existing = episode.details {
                    if existing.title != detail.title || existing.summary != detail.abstract {
                        existing.title = detail.title
                        existing.summary = detail.abstract
                        changed = true
                    }
                } else {
                    let record = LibraryEpisodeDetails(title: detail.title, summary: detail.abstract)
                    modelContext.insert(record)
                    episode.details = record
                    changed = true
                }
            }
            return changed
        }
    }

    // MARK: Records

    private func episodeRecord(for episode: TelevisionEpisode) throws -> LibraryEpisode? {
        try episodeRecord(identity: LibraryEpisode.identity(of: episode))
    }

    private func episodeRecord(identity: String) throws -> LibraryEpisode? {
        var descriptor = FetchDescriptor<LibraryEpisode>(predicate: #Predicate { $0.identity == identity })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func fetchSeries(named name: String) throws -> LibrarySeries? {
        let key = LibrarySeries.key(for: name)
        var descriptor = FetchDescriptor<LibrarySeries>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func seriesRecord(named name: String) throws -> LibrarySeries {
        if let existing = try fetchSeries(named: name) { return existing }
        let series = LibrarySeries(seriesName: name)
        modelContext.insert(series)
        return series
    }

    private func mediaFileRecord(named filename: String) throws -> LibraryMediaFile? {
        var descriptor = FetchDescriptor<LibraryMediaFile>(predicate: #Predicate { $0.filename == filename })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    /// Saves everything `body` changed together, or rolls all of it back.
    private func transaction<T>(_ body: () throws -> T) throws -> T {
        let result: T
        do {
            result = try body()
        } catch {
            modelContext.rollback()
            throw error
        }
        guard modelContext.hasChanges else { return result }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw DataManager.Error.errorSaving
        }
        return result
    }
}
