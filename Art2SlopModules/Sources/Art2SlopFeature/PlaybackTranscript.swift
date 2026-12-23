import Art2SlopCore
import Foundation

/// A single playback session's timed lines. Moving the slider never queries SQLite.
struct PlaybackTranscript: Sendable {
    private let segments: [TranscriptSegment]
    private let ordered: Bool

    init(segments: [TranscriptSegment]) {
        self.segments = segments
        ordered = zip(segments, segments.dropFirst()).allSatisfy { previous, next in
            previous.startMilliseconds < next.startMilliseconds && previous.endMilliseconds <= next.startMilliseconds
        }
    }

    func line(at seconds: TimeInterval) -> String? {
        guard seconds >= 0, let time = Int64(exactly: (seconds * 1_000).rounded()) else { return nil }
        let candidates: ArraySlice<TranscriptSegment>
        if ordered {
            // Only the last line to start and its successor can be closest.
            var lower = 0, upper = segments.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if segments[middle].startMilliseconds <= time { lower = middle + 1 }
                else { upper = middle }
            }
            candidates = segments[max(0, lower - 1)..<min(segments.count, lower + 1)]
        } else {
            // Overlapping or out-of-order speech can have an earlier active line.
            candidates = segments[...]
        }

        // Match caption_passage.sql. Prefer a line already heard on a tie,
        // then the latest start and finally the original transcript order.
        func rank(_ segment: TranscriptSegment) -> (Int64, Int, Int64) {
            let start = segment.startMilliseconds
            return (max(start - time, time - segment.endMilliseconds, 0), start > time ? 1 : 0, -start)
        }
        return candidates.min { rank($0) < rank($1) }?.text
    }
}

extension TelevisionStore {
    func playbackTranscript(at path: String) throws -> PlaybackTranscript? {
        let result = try fetch(.mediaByPath, ["relative_path": .text(path)])
        guard !result.rows.isEmpty else { return nil }
        let item = result.row(0)
        guard item["availability"].string == "present", item["probe_status"].string == "playable",
              let id = item["media_id"].string else { return nil }
        let segments = try transcriptSegments(mediaID: id)
        return segments.isEmpty ? nil : PlaybackTranscript(segments: segments)
    }
}
