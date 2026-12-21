import Foundation
import Art2SlopSharing
import Art2SlopModel

// The library's object graph is generated from
// Art2SlopDefinitions/Definitions/library.schema.json into Art2SlopModel:
// LibrarySeries, LibraryEpisode, LibraryEpisodeDetails and LibraryMediaFile.
// These extensions add how the app matches records, ignoring case and
// diacritics in series names, how a scan decides that a file needs another
// probe, and the value types playback uses.

extension LibrarySeries {
    /// The folded form of a series name that `key` holds.
    static func key(for name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    convenience init(seriesName: String) {
        self.init(key: LibrarySeries.key(for: seriesName), seriesName: seriesName)
    }

    /// A value copy for playback, for use off this model's context.
    var snapshot: TelevisionSeries {
        TelevisionSeries(seriesName: seriesName, currentEpisode: currentEpisode?.snapshot, artworkUrl: artworkUrl)
    }
}

extension LibraryEpisode {
    convenience init(_ episode: TelevisionEpisode) {
        self.init(
            identity: LibraryEpisode.identity(of: episode),
            seriesName: episode.seriesName,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            localUrl: episode.localUrl,
            timeWatched: episode.timeWatched ?? 0
        )
    }

    /// Series key, season and episode: one record per episode, whatever its file is called.
    static func identity(of episode: TelevisionEpisode) -> String {
        "\(LibrarySeries.key(for: episode.seriesName))\n\(episode.seasonNumber)\n\(episode.episodeNumber)"
    }

    /// A value copy for playback, for use off this model's context.
    var snapshot: TelevisionEpisode {
        var result = TelevisionEpisode(seriesName: seriesName, seasonNumber: seasonNumber,
                                       episodeNumber: episodeNumber, localUrl: localUrl, timeWatched: timeWatched)
        result.title = details?.title
        result.summary = details?.summary
        result.probe = probe
        return result
    }
}

extension LibraryMediaFile {
    convenience init(_ file: TelevisionMediaFile, addedAt: Date = Date()) {
        self.init(filename: file.filename, kind: file.kind.rawValue, addedAt: addedAt)
    }
}

/// The probe fields that LibraryEpisode and LibraryMediaFile share in the schema.
protocol TelevisionProbedRecord: AnyObject {
    var probeStatus: String { get set }
    var duration: Double? { get set }
    var hasVideo: Bool? { get set }
    var fileSize: Int? { get set }
    var contentModifiedAt: Date? { get set }
    var artworkUrl: URL? { get set }
}

extension LibraryEpisode: TelevisionProbedRecord {}
extension LibraryMediaFile: TelevisionProbedRecord {}

extension TelevisionProbedRecord {
    var status: TelevisionProbeStatus { TelevisionProbeStatus(rawValue: probeStatus) ?? .pending }

    /// A value copy for playback and the views.
    var probe: TelevisionMediaProbe {
        TelevisionMediaProbe(status: status, duration: duration, hasVideo: hasVideo, artworkUrl: artworkUrl)
    }

    /// What a scan does with a record whose file it found. The artwork moves
    /// to `artworkDirectory`, since iOS can move the app's folders; a frame
    /// the system cleared from Caches is made again by another probe. A file
    /// whose size or modification date changed since its probe is probed again.
    func refreshProbe(attributes: TelevisionFileAttributes, artworkDirectory: URL?) {
        if let artworkDirectory, let name = artworkUrl?.lastPathComponent {
            let current = artworkDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: current.path) {
                if artworkUrl != current { artworkUrl = current }
            } else {
                artworkUrl = nil
                if hasVideo == true { markPending() }
            }
        }
        if status != .pending, !attributes.matches(size: fileSize, contentModifiedAt: contentModifiedAt) {
            markPending()
        }
    }

    /// Records a probe's findings. The caller removes the frame they replace.
    func apply(_ result: TelevisionProbeResult) {
        probeStatus = result.status.rawValue
        duration = result.duration
        hasVideo = result.hasVideo
        fileSize = result.attributes.size
        contentModifiedAt = result.attributes.contentModifiedAt
        artworkUrl = result.artworkUrl
    }

    private func markPending() {
        guard status != .pending else { return }
        probeStatus = TelevisionProbeStatus.pending.rawValue
    }
}

extension LibrarySeries {
    /// The frame of its earliest episode, by season and episode, that has one
    /// and whose file is still there.
    var earliestArtwork: URL? {
        episodes
            .filter { $0.artworkUrl != nil && FileManager.default.fileExists(atPath: $0.localUrl.path) }
            .min { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }?
            .artworkUrl
    }
}
