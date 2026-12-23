import SwiftUI
import UIKit
import Vision

/// Only the count leaves the detector. The original frame is already upright
/// because TranscriptFrameLoader applies the video track's preferred transform.
actor CaptionFaceDetector {
    enum Outcome: Equatable, Sendable {
        case count(Int)
        case unavailable

        var message: String {
            switch self {
            case .count(0): return "No faces detected"
            case .count(1): return "1 face detected"
            case .count(let count): return "\(count) faces detected"
            case .unavailable: return "Face detection unavailable"
            }
        }
    }

    /// Vision's synchronous work runs on this actor, away from the editor.
    func detect(in image: CGImage?) async -> Outcome? {
        guard !Task.isCancelled else { return nil }
        guard let image else { return .unavailable }
        let request = VNDetectFaceRectanglesRequest()
        return await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
                guard !Task.isCancelled else { return nil }
                guard let faces = request.results else { return .unavailable }
                return .count(faces.count)
            } catch {
                return Task.isCancelled ? nil : .unavailable
            }
        } onCancel: {
            request.cancel()
        }
    }
}

@MainActor
struct CaptionFaceDetection: View {
    let frame: UIImage
    @State private var result: (frame: UIImage, outcome: CaptionFaceDetector.Outcome)?

    var body: some View {
        LabeledContent("Original frame") {
            if let result, result.frame === frame {
                Text(result.outcome.message)
            } else {
                ProgressView("Checking for faces…")
            }
        }
        .accessibilityIdentifier("tv.caption.faces")
        .task(id: ObjectIdentifier(frame), priority: .utility) {
            guard result?.frame !== frame else { return }
            let outcome = await CaptionFaceDetector().detect(in: frame.cgImage)
            guard let outcome, !Task.isCancelled else { return }
            result = (frame, outcome)
        }
    }
}
