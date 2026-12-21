import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What AVFoundation found when it last opened a file, as the library's
/// `probeStatus` records it: pending until the probe, and again after the
/// file changes.
enum TelevisionProbeStatus: String, Sendable, Equatable {
    case pending, playable, unsupported
}

/// What the library knows about a file from its last probe, carried by the
/// episode and file values that playback and the views use.
struct TelevisionMediaProbe: Sendable, Equatable {
    var status: TelevisionProbeStatus = .pending
    /// Seconds.
    var duration: TimeInterval?
    /// Nil until probed. An episode or a file named as a video can be audio only.
    var hasVideo: Bool?
    /// A frame from the video, saved in the artwork folder in Caches.
    var artworkUrl: URL?
}

/// A file's size and modification date. A scan that finds other values than
/// the probe recorded probes the file again.
struct TelevisionFileAttributes: Sendable, Equatable {
    var size: Int?
    var contentModifiedAt: Date?

    init(size: Int?, contentModifiedAt: Date?) {
        self.size = size
        self.contentModifiedAt = contentModifiedAt
    }

    init(of url: URL) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        self.init(size: values?.fileSize, contentModifiedAt: values?.contentModificationDate)
    }

    /// Whether these are the attributes a probe recorded. A value either side
    /// does not know matches anything.
    func matches(size recordedSize: Int?, contentModifiedAt recordedDate: Date?) -> Bool {
        if let size, let recordedSize, size != recordedSize { return false }
        if let contentModifiedAt, let recordedDate,
           abs(contentModifiedAt.timeIntervalSince(recordedDate)) > 0.001 { return false }
        return true
    }
}

/// A present file whose record a scan left pending.
struct TelevisionProbeRequest: Sendable, Hashable {
    enum Item: Sendable, Hashable {
        /// An episode, by its library identity.
        case episode(identity: String)
        /// A plain video or audio file, by its name in Documents.
        case file(filename: String)
    }

    let item: Item
    let url: URL
}

/// What AVFoundation found in one file.
struct TelevisionProbeResult: Sendable, Equatable {
    var status: TelevisionProbeStatus
    var duration: TimeInterval?
    var hasVideo: Bool?
    /// The frame saved for a video.
    var artworkUrl: URL?
    /// The file's attributes just before the probe opened it.
    var attributes: TelevisionFileAttributes

    static func unsupported(_ attributes: TelevisionFileAttributes) -> TelevisionProbeResult {
        TelevisionProbeResult(status: .unsupported, duration: nil, hasVideo: nil, artworkUrl: nil, attributes: attributes)
    }
}

/// One pass over the files scans left pending.
struct TelevisionProbePass: Sendable, Equatable {
    /// A record changed, so listing the library again shows more.
    var recorded = false
    /// A file was left for later because something was still writing it.
    var isWaiting = false

    /// How long a file must go unmodified before the probe opens it, so a
    /// copy in progress through Finder is not recorded as unsupported.
    static let settleInterval: TimeInterval = 5
}

/// Opens one file and reports what it holds. Tests supply their own answers.
protocol TelevisionMediaProbing: Sendable {
    func probe(_ url: URL) async -> TelevisionProbeResult
}

/// AVFoundation's answer: whether the file plays, how long it is, whether it
/// has video and, for a video, one frame saved as a JPEG in `artworkDirectory`.
/// Nothing leaves the device.
struct AVFoundationMediaProber: TelevisionMediaProbing {
    /// Where frames are saved. Nil saves none.
    let artworkDirectory: URL?
    /// The longest side of a saved frame, in pixels.
    var maximumArtworkSide: CGFloat = 640

    func probe(_ url: URL) async -> TelevisionProbeResult {
        let attributes = TelevisionFileAttributes(of: url)
        let asset = AVURLAsset(url: url)
        do {
            let (isPlayable, length) = try await asset.load(.isPlayable, .duration)
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            guard isPlayable, !video.isEmpty || !audio.isEmpty else { return .unsupported(attributes) }
            let seconds = length.seconds
            let duration = seconds.isFinite && seconds > 0 ? seconds : nil
            var artworkUrl: URL?
            if !video.isEmpty, let artworkDirectory {
                artworkUrl = await Self.saveFrame(
                    of: asset, duration: duration, in: artworkDirectory, maximumSide: maximumArtworkSide
                )
            }
            return TelevisionProbeResult(
                status: .playable, duration: duration, hasVideo: !video.isEmpty,
                artworkUrl: artworkUrl, attributes: attributes
            )
        } catch {
            return .unsupported(attributes)
        }
    }

    /// A frame a tenth of the way in, and at most a minute in, which is past
    /// most opening black frames. Nil when no frame could be read or saved;
    /// the video still plays.
    static func saveFrame(of asset: AVAsset, duration: TimeInterval?, in directory: URL, maximumSide: CGFloat) async -> URL? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumSide, height: maximumSide)
        let seconds = min((duration ?? 0) * 0.1, 60)
        do {
            let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return nil }
            CGImageDestinationAddImage(
                destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
            )
            guard CGImageDestinationFinalize(destination) else { return nil }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(UUID().uuidString.lowercased() + ".jpg")
            try (data as Data).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

/// Probes what the library's scans left pending, for AppManager's refresh.
@MainActor
protocol TelevisionLibraryProbing: AnyObject {
    func probePendingMedia() async throws -> TelevisionProbePass
}

@MainActor
final class DataManagerLibraryProbing: TelevisionLibraryProbing {
    private let dataManager: DataManager
    private let prober: any TelevisionMediaProbing

    init(dataManager: DataManager, prober: (any TelevisionMediaProbing)? = nil) {
        self.dataManager = dataManager
        self.prober = prober ?? AVFoundationMediaProber(artworkDirectory: dataManager.artworkDirectory)
    }

    func probePendingMedia() async throws -> TelevisionProbePass {
        try await dataManager.probePendingMedia(using: prober)
    }
}
