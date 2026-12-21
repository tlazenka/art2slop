import AVFoundation
import UIKit

/// Capture the original local frame independently of the player's current seek.
enum TranscriptFrameLoader {
    enum Failure: Error { case invalidRequest }

    static func load(url: URL, at seconds: TimeInterval) async throws -> UIImage {
        try Task.checkCancellation()
        let (generator, time) = try request(url: url, at: seconds)
        return try await withTaskCancellationHandler {
            let (frame, _) = try await generator.image(at: time)
            try Task.checkCancellation()
            return UIImage(cgImage: frame)
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    static func request(url: URL, at seconds: TimeInterval) throws -> (AVAssetImageGenerator, CMTime) {
        guard url.isFileURL, seconds.isFinite, seconds >= 0 else { throw Failure.invalidRequest }
        let time = CMTime(seconds: seconds, preferredTimescale: 1_000)
        guard time.isNumeric else { throw Failure.invalidRequest }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1_920, height: 1_920)
        // Preserve the transcript's millisecond timestamp even between keyframes.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return (generator, time)
    }
}
