import Foundation
import Art2SlopSharing

/// A video or audio file in Documents that is not an episode, such as a video
/// shared from Photos or a sleep story. Its library identity is its filename;
/// playback progress lives in LibraryMediaFile.
struct TelevisionMediaFile: Sendable, Identifiable {
    let filename: String
    let kind: TelevisionMediaKind
    let localUrl: URL
    var timeWatched: TimeInterval?
    /// What AVFoundation found in the file, from the library.
    var probe = TelevisionMediaProbe()
    /// When the library first found the file; nil until a scan records it.
    var addedAt: Date? = nil

    var id: URL { localUrl }

    var title: String {
        let stem = (filename as NSString).deletingPathExtension
        return stem.isEmpty ? filename : stem
    }

    var isAudio: Bool { kind == .audio }
}

extension TelevisionMediaFile {
    /// Nil for anything the episode library owns or that is not playable media.
    init?(at url: URL) {
        let filename = url.lastPathComponent
        guard let name = TelevisionMediaFileName(filename: filename), name.episode == nil else { return nil }
        self.init(filename: filename, kind: name.kind, localUrl: url, timeWatched: nil, probe: TelevisionMediaProbe())
    }
}

/// The library item a playback session plays: an episode or a plain file.
enum PlaybackMedia: Sendable, Identifiable {
    case episode(TelevisionEpisode)
    case file(TelevisionMediaFile)

    var id: URL { localUrl }

    var localUrl: URL {
        switch self {
        case let .episode(episode): return episode.localUrl
        case let .file(file): return file.localUrl
        }
    }

    var episode: TelevisionEpisode? {
        guard case let .episode(episode) = self else { return nil }
        return episode
    }

    var file: TelevisionMediaFile? {
        guard case let .file(file) = self else { return nil }
        return file
    }

    var probe: TelevisionMediaProbe {
        switch self {
        case let .episode(episode): return episode.probe
        case let .file(file): return file.probe
        }
    }

    var title: String {
        switch self {
        case let .episode(episode): return episode.titleMedium
        case let .file(file): return file.title
        }
    }

    /// Audio shows its title in place of an empty picture. An episode can be
    /// audio too, when it is an MPEG-4 audio file. Once probed, the file's
    /// tracks decide, so a video file with only a soundtrack counts as audio.
    var isAudio: Bool {
        if let hasVideo = probe.hasVideo { return !hasVideo }
        switch self {
        case let .episode(episode):
            return TelevisionMediaKind(filenameExtension: episode.localUrl.pathExtension) == .audio
        case let .file(file):
            return file.isAudio
        }
    }

    /// For messages such as "This audio file could not be played."
    var noun: String {
        switch self {
        case .episode: return "episode"
        case let .file(file): return file.isAudio ? "audio file" : "video"
        }
    }
}
