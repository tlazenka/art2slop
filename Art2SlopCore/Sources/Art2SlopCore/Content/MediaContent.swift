import Foundation

// The library as the core's media_item rows, and the transcripts made from
// those files. A caller that keeps its own library (the app keeps SwiftData)
// mirrors it here after each scan, so transcripts, summaries and search have
// rows to hang on.

/// One file a library scan found, as the scan statements take it.
public struct MediaRecord: Equatable, Sendable {
    public struct Episode: Equatable, Sendable {
        public var seriesName: String
        public var seasonNumber: Int
        public var episodeNumber: Int
        /// media_item.episode_key: one series, season and episode, however the file is named.
        public var key: String

        public init(seriesName: String, seasonNumber: Int, episodeNumber: Int, key: String) {
            self.seriesName = seriesName
            self.seasonNumber = seasonNumber
            self.episodeNumber = episodeNumber
            self.key = key
        }
    }

    public enum Probe: Equatable, Sendable {
        case pending
        /// `hasAudio` nil: the caller's probe did not look for audio.
        case playable(durationMilliseconds: Int64, hasVideo: Bool?, hasAudio: Bool?)
        case unsupported
    }

    /// The path below the library folder, such as `Show - S01E02.mp4`.
    public var relativePath: String
    public var title: String
    public var episode: Episode?
    public var fileSizeBytes: Int64
    public var contentModified: Date
    public var probe: Probe

    public init(relativePath: String, title: String, episode: Episode? = nil, fileSizeBytes: Int64,
                contentModified: Date, probe: Probe) {
        self.relativePath = relativePath
        self.title = title
        self.episode = episode
        self.fileSizeBytes = fileSizeBytes
        self.contentModified = contentModified
        self.probe = probe
    }
}

/// One timed piece of a transcript, on the media's millisecond timeline.
public struct TranscriptSegment: Equatable, Sendable {
    public var startMilliseconds: Int64
    public var endMilliseconds: Int64
    public var text: String

    public init(startMilliseconds: Int64, endMilliseconds: Int64, text: String) {
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
    }
}

/// transcript.engine.
public enum TranscriptEngine: String, Sendable {
    case speechAnalyzer = "speech_analyzer"
    case sfSpeechRecognizer = "sf_speech_recognizer"
}

/// A row of queries/transcription_pending.sql: an item to transcribe and its
/// latest transcription workflow, if there has been one.
public struct PendingTranscription: Equatable, Sendable {
    public let mediaID: String
    public let relativePath: String
    public let title: String
    public let durationMilliseconds: Int64?
    public let instanceID: String?
    public let state: TranscriptionWorkflow.State?
}

/// queries/transcription_status.sql: the present, playable library by stage.
public struct TranscriptionProgress: Equatable, Sendable {
    public var transcribed = 0
    public var waiting = 0
    public var failed = 0
    public var skipped = 0

    public init(transcribed: Int = 0, waiting: Int = 0, failed: Int = 0, skipped: Int = 0) {
        self.transcribed = transcribed
        self.waiting = waiting
        self.failed = failed
        self.skipped = skipped
    }

    public var total: Int { transcribed + waiting + failed + skipped }
}

extension TelevisionStore {
    /// Mirrors one complete library scan, in one transaction, with the scan
    /// statements in their documented order: anything not in `records` is
    /// marked missing; a missing episode that reappeared under a new name
    /// moves; each file is upserted; then each probed file's result is
    /// recorded, which applies only while the row is pending.
    public func reconcileLibrary(_ records: [MediaRecord], at instant: Date = Date()) throws {
        let now = SQLValue.integer(unixMicroseconds(instant))
        let paths = JSONValue.array(records.map { .string($0.relativePath) })
        try inTransaction {
            try run(.mediaMarkMissing, ["present_paths_json": .text(paths.canonicalText)])
            for record in records {
                let size = SQLValue.integer(record.fileSizeBytes)
                let modified = SQLValue.integer(unixMicroseconds(record.contentModified))
                if let episode = record.episode {
                    try run(.mediaRelocateEpisode, [
                        "relative_path": .text(record.relativePath), "file_size_bytes": size,
                        "content_modified_us": modified, "episode_key": .text(episode.key), "now_us": now,
                    ])
                }
                try run(.mediaUpsert, [
                    "media_id": .text(UUID().uuidString.lowercased()),
                    "relative_path": .text(record.relativePath),
                    "title": .text(String(record.title.prefix(200))),
                    "series_name": record.episode.map { .text(String($0.seriesName.prefix(200))) } ?? .null,
                    "season_number": record.episode.map { .integer(Int64($0.seasonNumber)) } ?? .null,
                    "episode_number": record.episode.map { .integer(Int64($0.episodeNumber)) } ?? .null,
                    "episode_key": record.episode.map { .text($0.key) } ?? .null,
                    "file_size_bytes": size,
                    "content_modified_us": modified,
                    "now_us": now,
                ])
                guard record.probe != .pending, let id = try self.mediaID(at: record.relativePath) else { continue }
                switch record.probe {
                case .pending:
                    continue
                case let .playable(duration, hasVideo, hasAudio):
                    try run(.mediaRecordProbe, [
                        "media_id": .text(id), "probe_status": .text("playable"),
                        "duration_ms": .integer(max(duration, 0)),
                        "has_video": hasVideo.map { .integer($0 ? 1 : 0) } ?? .null,
                        "has_audio": hasAudio.map { .integer($0 ? 1 : 0) } ?? .null,
                    ])
                case .unsupported:
                    try run(.mediaRecordProbe, [
                        "media_id": .text(id), "probe_status": .text("unsupported"),
                        "duration_ms": .null, "has_video": .null, "has_audio": .null,
                    ])
                }
            }
        }
    }

    /// The media_id of the row at `relativePath`, if there is one.
    public func mediaID(at relativePath: String) throws -> String? {
        let rows = try fetch(.mediaByPath, ["relative_path": .text(relativePath)])
        guard !rows.rows.isEmpty else { return nil }
        return rows.row(0)["media_id"].string
    }

    /// Items to transcribe next, oldest first.
    public func pendingTranscriptions(limit: Int = 20) throws -> [PendingTranscription] {
        let rows = try fetch(.transcriptionPending, ["limit": .integer(Int64(max(limit, 0)))])
        return (0..<rows.rows.count).compactMap { index in
            let row = rows.row(index)
            guard let mediaID = row["media_id"].string, let path = row["relative_path"].string,
                  let title = row["title"].string else { return nil }
            return PendingTranscription(
                mediaID: mediaID, relativePath: path, title: title,
                durationMilliseconds: row["duration_ms"].int64,
                instanceID: row["instance_id"].string,
                state: row["state"].string.flatMap(TranscriptionWorkflow.State.init(rawValue:))
            )
        }
    }

    public func transcriptionProgress() throws -> TranscriptionProgress {
        let rows = try fetch(.transcriptionStatus)
        var progress = TranscriptionProgress()
        for index in 0..<rows.rows.count {
            let row = rows.row(index)
            let items = Int(row["items"].int64 ?? 0)
            switch row["stage"].string {
            case "transcribed": progress.transcribed = items
            case "waiting": progress.waiting = items
            case "failed": progress.failed = items
            case "skipped": progress.skipped = items
            default: break
            }
        }
        return progress
    }

    /// Writes a whole transcript in one transaction: a new partial transcript,
    /// each segment in order, then completion, which fills media_search.
    /// Blank segments are dropped. Returns the word count stored.
    @discardableResult
    public func saveTranscript(
        mediaID: String,
        locale: String,
        engine: TranscriptEngine,
        segments: [TranscriptSegment],
        at instant: Date = Date()
    ) throws -> Int {
        let kept = segments.compactMap { segment -> TranscriptSegment? in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TranscriptSegment(
                startMilliseconds: max(segment.startMilliseconds, 0),
                endMilliseconds: max(segment.endMilliseconds, segment.startMilliseconds, 0),
                text: text
            )
        }
        let words = kept.reduce(0) { $0 + Self.wordCount($1.text) }
        try inTransaction {
            try run(.transcriptBegin, [
                "media_id": .text(mediaID), "locale": .text(locale), "engine": .text(engine.rawValue),
                "now_us": .integer(unixMicroseconds(instant)),
            ])
            for (ordinal, segment) in kept.enumerated() {
                try run(.transcriptSegmentAppend, [
                    "media_id": .text(mediaID), "ordinal": .integer(Int64(ordinal)),
                    "start_ms": .integer(segment.startMilliseconds), "end_ms": .integer(segment.endMilliseconds),
                    "text": .text(segment.text),
                ])
            }
            try run(.transcriptComplete, ["media_id": .text(mediaID), "word_count": .integer(Int64(words))])
        }
        return words
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }
}

// MARK: Details from transcripts

/// One row of media_keyword.
public struct MediaKeyword: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case person, place, organization, topic
    }

    public var keyword: String
    public var kind: Kind
    /// Relative importance in the item, greater than 0, the heaviest 1.
    public var weight: Double

    public init(keyword: String, kind: Kind, weight: Double) {
        self.keyword = keyword
        self.kind = kind
        self.weight = weight
    }
}

/// What the details step writes from one transcript.
public struct MediaDetails: Equatable, Sendable {
    /// media_summary.model.
    public enum Model: String, Sendable {
        case foundationModels = "foundation_models"
        case extractive
    }

    public var title: String?
    public var abstract: String?
    public var funFact: String?
    public var keywords: [MediaKeyword]

    public init(title: String? = nil, abstract: String? = nil, funFact: String? = nil, keywords: [MediaKeyword] = []) {
        self.title = title
        self.abstract = abstract
        self.funFact = funFact
        self.keywords = keywords
    }
}

/// A row of queries/summary_pending.sql: a complete transcript whose
/// transcription workflow has not finished, and where that workflow stands.
public struct PendingSummary: Equatable, Sendable {
    public let mediaID: String
    public let title: String
    public let seriesName: String?
    public let locale: String
    public let engine: TranscriptEngine
    public let wordCount: Int
    public let instanceID: String?
    public let state: TranscriptionWorkflow.State?
}

/// A row of queries/media_details.sql.
public struct StoredMediaDetails: Equatable, Sendable {
    public let mediaID: String
    public let relativePath: String
    public let title: String?
    public let abstract: String?
    public let funFact: String?
    /// The heaviest first, at most eight.
    public let keywords: [String]

    public init(mediaID: String, relativePath: String, title: String? = nil, abstract: String? = nil,
                funFact: String? = nil, keywords: [String] = []) {
        self.mediaID = mediaID
        self.relativePath = relativePath
        self.title = title
        self.abstract = abstract
        self.funFact = funFact
        self.keywords = keywords
    }

    public var isEmpty: Bool { title == nil && abstract == nil && funFact == nil && keywords.isEmpty }
}

extension TelevisionStore {
    public func pendingSummaries(limit: Int = 20) throws -> [PendingSummary] {
        let rows = try fetch(.summaryPending, ["limit": .integer(Int64(max(limit, 0)))])
        return (0..<rows.rows.count).compactMap { index in
            let row = rows.row(index)
            guard let mediaID = row["media_id"].string, let title = row["title"].string,
                  let locale = row["locale"].string,
                  let engine = row["engine"].string.flatMap(TranscriptEngine.init(rawValue:)) else { return nil }
            return PendingSummary(
                mediaID: mediaID, title: title, seriesName: row["series_name"].string, locale: locale,
                engine: engine, wordCount: Int(row["word_count"].int64 ?? 0),
                instanceID: row["instance_id"].string,
                state: row["state"].string.flatMap(TranscriptionWorkflow.State.init(rawValue:))
            )
        }
    }

    /// A complete transcript's segments, in order; empty without one.
    public func transcriptSegments(mediaID: String) throws -> [TranscriptSegment] {
        let rows = try fetch(.transcriptText, ["media_id": .text(mediaID)])
        return (0..<rows.rows.count).compactMap { index in
            let row = rows.row(index)
            guard let start = row["start_ms"].int64, let end = row["end_ms"].int64, let text = row["text"].string else {
                return nil
            }
            return TranscriptSegment(startMilliseconds: start, endMilliseconds: end, text: text)
        }
    }

    /// Replaces everything written from `mediaID`'s transcript in one
    /// statement file. Blank parts are left out; text is cut to what the
    /// tables allow, and a keyword appears once, ignoring case.
    public func saveDetails(mediaID: String, model: MediaDetails.Model, details: MediaDetails, at instant: Date = Date()) throws {
        func text(_ value: String?, limit: Int) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return String(trimmed.prefix(limit))
        }
        var summaries: [JSONValue] = []
        for (kind, value, limit) in [("title", details.title, 200), ("abstract", details.abstract, 2000), ("fun_fact", details.funFact, 2000)] {
            if let written = text(value, limit: limit) {
                summaries.append(.object(["kind": .string(kind), "text": .string(written)]))
            }
        }
        var seen = Set<String>()
        var keywords: [JSONValue] = []
        for keyword in details.keywords {
            guard let written = text(keyword.keyword, limit: 60), seen.insert(written.lowercased()).inserted else { continue }
            keywords.append(.object([
                "keyword": .string(written), "kind": .string(keyword.kind.rawValue),
                "weight": .number(keyword.weight > 0 ? keyword.weight : 0.01),
            ]))
        }
        try inTransaction {
            try run(.mediaDetailsReplace, [
                "media_id": .text(mediaID), "model": .text(model.rawValue),
                "summaries_json": .text(JSONValue.array(summaries).canonicalText),
                "keywords_json": .text(JSONValue.array(keywords).canonicalText),
                "now_us": .integer(unixMicroseconds(instant)),
            ])
        }
    }

    /// The events of `mediaID`'s transcription workflows, oldest first.
    public func transcriptionHistory(mediaID: String) throws -> [TranscriptionWorkflow.Event] {
        let rows = try fetch(.transcriptionHistory, ["media_id": .text(mediaID)])
        return rows.values("event").compactMap { $0.string.flatMap(TranscriptionWorkflow.Event.init(rawValue:)) }
    }

    /// Every present item, with what was written from its transcript.
    public func storedDetails() throws -> [StoredMediaDetails] {
        let rows = try fetch(.mediaDetails)
        return (0..<rows.rows.count).compactMap { index in
            let row = rows.row(index)
            guard let mediaID = row["media_id"].string, let path = row["relative_path"].string else { return nil }
            return StoredMediaDetails(
                mediaID: mediaID, relativePath: path, title: row["title"].string, abstract: row["abstract"].string,
                funFact: row["fun_fact"].string,
                keywords: row["keywords"].string.map { $0.split(separator: "\n").map(String.init) } ?? []
            )
        }
    }
}

// MARK: Search in transcripts

/// The same two lines of context on either side as a transcript search hit.
public struct CaptionPassage: Equatable, Sendable {
    public let line: String
    public let precedingLines: [String]
    public let followingLines: [String]
}

extension TelevisionStore {
    public func captionPassage(at relativePath: String, milliseconds: Int64) throws -> CaptionPassage? {
        guard milliseconds >= 0 else { return nil }
        let rows = try fetch(.captionPassage, [
            "relative_path": .text(relativePath), "time_ms": .integer(milliseconds),
        ])
        var before: [String] = [], after: [String] = []
        var line: String?
        for index in rows.rows.indices {
            let row = rows.row(index)
            guard let distance = row["distance"].int64, let text = row["text"].string else { continue }
            if distance < 0 { before.append(text) }
            else if distance > 0 { after.append(text) }
            else { line = text }
        }
        guard let line else { return nil }
        return CaptionPassage(line: line, precedingLines: before, followingLines: after)
    }
}

/// A row of queries/transcript_matches.sql: an item's best line for a search.
public struct TranscriptMatch: Equatable, Sendable, Identifiable {
    public let mediaID: String
    public let relativePath: String
    /// The title written from the transcript, or the scan's.
    public let title: String
    public let seriesName: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let line: String
    /// When the line starts on the item's timeline.
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64
    /// Lines of the item that match, the best one included.
    public let matchingLines: Int
    /// Up to two adjacent segments on each side, in transcript order.
    public let precedingLines: [String]
    public let followingLines: [String]

    public var id: String { mediaID }

    public init(mediaID: String, relativePath: String, title: String, seriesName: String? = nil,
                seasonNumber: Int? = nil, episodeNumber: Int? = nil, line: String,
                startMilliseconds: Int64, endMilliseconds: Int64, matchingLines: Int = 1,
                precedingLines: [String] = [], followingLines: [String] = []) {
        self.mediaID = mediaID
        self.relativePath = relativePath
        self.title = title
        self.seriesName = seriesName
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.line = line
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.matchingLines = matchingLines
        self.precedingLines = precedingLines
        self.followingLines = followingLines
    }
}

extension TelevisionStore {
    /// Items whose transcript says every term of `query` in one line, the
    /// best lines first; none for input without letters or digits.
    public func transcriptMatches(_ query: SearchQuery, limit: Int = 50) throws -> [TranscriptMatch] {
        guard let expression = query.ftsExpression else { return [] }
        let rows = try fetch(.transcriptMatches, [
            "fts_query": .text(expression), "limit": .integer(Int64(max(limit, 0))),
        ])
        return (0..<rows.rows.count).compactMap { index in
            let row = rows.row(index)
            guard let mediaID = row["media_id"].string, let path = row["relative_path"].string,
                  let title = row["title"].string, let line = row["line"].string,
                  let start = row["start_ms"].int64, let end = row["end_ms"].int64 else { return nil }
            return TranscriptMatch(
                mediaID: mediaID, relativePath: path, title: title, seriesName: row["series_name"].string,
                seasonNumber: row["season_number"].int64.map(Int.init),
                episodeNumber: row["episode_number"].int64.map(Int.init),
                line: line, startMilliseconds: start, endMilliseconds: end,
                matchingLines: Int(row["matching_lines"].int64 ?? 1),
                precedingLines: [row["before_2"], row["before_1"]].compactMap(\.string),
                followingLines: [row["after_1"], row["after_2"]].compactMap(\.string)
            )
        }
    }
}

extension TelevisionStore {
    /// Words said in the library that complete the word being typed in
    /// `query` (two letters or more), the words said in the most lines first.
    /// Only words that a present, playable file with a complete transcript
    /// says are given, and never the word as typed.
    public func transcriptWords(completing query: SearchQuery, limit: Int = 3) throws -> [String] {
        guard let prefix = query.wordPrefix, prefix.count >= 2 else { return [] }
        let rows = try fetch(.transcriptWords, ["prefix": .text(prefix), "limit": .integer(Int64(max(limit, 0)))])
        return (0..<rows.rows.count).compactMap { rows.row($0)["word"].string }
    }
}

// MARK: Topics shared between items

/// A library item as queries/media_topic_neighbors.sql takes it: a series by
/// name, or a file by its title.
public struct TopicItem: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case series, file
    }

    public let kind: Kind
    public let name: String

    public init(kind: Kind, name: String) {
        self.kind = kind
        self.name = name
    }
}

/// An item that shares names and topics written from transcripts with an
/// anchor, with its three heaviest shared words.
public struct TopicNeighbor: Equatable, Sendable {
    public let anchor: TopicItem
    public let item: TopicItem
    public let shared: Int
    public let similarity: Double
    public let words: [String]

    public init(anchor: TopicItem, item: TopicItem, shared: Int, similarity: Double, words: [String]) {
        self.anchor = anchor
        self.item = item
        self.shared = shared
        self.similarity = similarity
        self.words = words
    }
}

extension TelevisionStore {
    /// For each of `anchors`, at most `limit` present, playable items that
    /// share two or more transcript words with it, the most similar first.
    public func topicNeighbors(of anchors: [TopicItem], limit: Int = 2) throws -> [TopicNeighbor] {
        guard !anchors.isEmpty else { return [] }
        let json = try JSONSerialization.data(withJSONObject: anchors.map { ["type": $0.kind.rawValue, "name": $0.name] })
        let rows = try fetch(.mediaTopicNeighbors, [
            "anchors_json": .text(String(decoding: json, as: UTF8.self)), "limit": .integer(Int64(max(limit, 0))),
        ])
        return (0..<rows.rows.count).compactMap { index in
            let row = rows.row(index)
            guard let anchorKind = row["anchor_type"].string.flatMap(TopicItem.Kind.init(rawValue:)),
                  let anchorName = row["anchor_name"].string,
                  let kind = row["item_type"].string.flatMap(TopicItem.Kind.init(rawValue:)),
                  let name = row["item_name"].string else { return nil }
            return TopicNeighbor(
                anchor: TopicItem(kind: anchorKind, name: anchorName), item: TopicItem(kind: kind, name: name),
                shared: Int(row["shared"].int64 ?? 0), similarity: row["similarity"].double ?? 0,
                words: ["word_1", "word_2", "word_3"].compactMap { row[$0].string }
            )
        }
    }
}
