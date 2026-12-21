import Foundation
import UniformTypeIdentifiers

/// What the library plays. Audio comes first: MPEG-4 audio (.m4a) conforms to
/// public.movie as well as public.audio, yet it has no picture. Any other
/// movie is a video. Other audiovisual content is not playable here.
package enum TelevisionMediaKind: String, Sendable, CaseIterable {
    case video
    case audio

    package init?(type: UTType) {
        if type.conforms(to: .audio) {
            self = .audio
        } else if type.conforms(to: .movie) {
            self = .video
        } else {
            return nil
        }
    }

    package init?(filenameExtension: String) {
        guard !filenameExtension.isEmpty, let type = UTType(filenameExtension: filenameExtension) else { return nil }
        self.init(type: type)
    }
}

/// One classification for the share extension, direct imports, and the library
/// scan. Episode identity is the legacy library's, unchanged: a movie type whose
/// name parses as an episode, including the legacy empty-series case. MPEG-4
/// audio is a movie type, so an .m4a can be an episode, as it always could;
/// other audio, such as MP3, never is.
package struct TelevisionMediaFileName: Sendable {
    package let filename: String
    package let kind: TelevisionMediaKind
    package let episode: TelevisionEpisodeFileName?

    package init?(filename: String) {
        let fileExtension = (filename as NSString).pathExtension
        guard !fileExtension.isEmpty, let type = UTType(filenameExtension: fileExtension),
              let kind = TelevisionMediaKind(type: type) else { return nil }
        self.filename = filename
        self.kind = kind
        // The same test as the legacy scan, FileManager.isMovieFilename.
        episode = type.conforms(to: .movie) ? TelevisionEpisodeFileName(filename: filename) : nil
    }

    /// The display title of a plain video or audio file: its name without the extension.
    package var title: String {
        let stem = (filename as NSString).deletingPathExtension
        return stem.isEmpty ? filename : stem
    }

    /// The filename to try after `filename` is taken: "Clip 2.mov", "Clip 3.mov", ...
    /// `number` 1 is the filename itself.
    package static func numbered(_ filename: String, _ number: Int) -> String {
        guard number > 1 else { return filename }
        let ext = (filename as NSString).pathExtension
        let stem = (filename as NSString).deletingPathExtension
        return ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
    }
}
