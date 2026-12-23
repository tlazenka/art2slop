import Foundation
import Art2SlopCore

/// A line found in a file's transcript, with the file located in Documents.
struct TelevisionTranscriptLine: Hashable, Sendable {
    let url: URL
    /// The title written from the transcript, or the one from the file's name.
    let title: String
    let line: String
    let startMilliseconds: Int64
    let endMilliseconds: Int64
    /// Lines of the file that match, this one included.
    let matchingLines: Int
    var precedingLines: [String] = []
    var followingLines: [String] = []
}

/// Finds what is said in the library's transcripts.
protocol TelevisionTranscriptSearching: Sendable {
    /// Files whose transcript says every word of `text` in one line, each
    /// with its best line, the best first. Words match as prefixes, and case
    /// and accents are ignored.
    func lines(matching text: String, limit: Int) async throws -> [TelevisionTranscriptLine]

    /// Words said in the library that complete the word `text` ends with,
    /// lowercase and without accents, the most said first.
    func words(completing text: String, limit: Int) async throws -> [String]
}

extension TelevisionContentLibrary: TelevisionTranscriptSearching {
    func words(completing text: String, limit: Int) async throws -> [String] {
        try await store.transcriptWords(completing: SearchQuery(text), limit: limit)
    }

    func lines(matching text: String, limit: Int) async throws -> [TelevisionTranscriptLine] {
        let matches = try await store.transcriptMatches(SearchQuery(text), limit: limit)
        return matches.map { match in
            TelevisionTranscriptLine(
                url: documentsDirectory.appendingPathComponent(match.relativePath), title: match.title,
                line: match.line, startMilliseconds: match.startMilliseconds,
                endMilliseconds: match.endMilliseconds, matchingLines: match.matchingLines,
                precedingLines: match.precedingLines, followingLines: match.followingLines
            )
        }
    }
}

/// The app's transcript search: the shared content store, opened on first
/// use. Nothing is found while the store cannot open.
struct TelevisionSharedTranscriptSearch: TelevisionTranscriptSearching {
    func lines(matching text: String, limit: Int) async throws -> [TelevisionTranscriptLine] {
        guard let content = await Self.content() else { return [] }
        return try await content.lines(matching: text, limit: limit)
    }

    func words(completing text: String, limit: Int) async throws -> [String] {
        guard let content = await Self.content() else { return [] }
        return try await content.words(completing: text, limit: limit)
    }

    @MainActor
    private static func content() async -> TelevisionContentLibrary? {
        await TelevisionContentService.shared.queue()?.content
    }
}

/// Finds library items that share names and topics written from their
/// transcripts, for the home screen when play history is thin.
protocol TelevisionTopicNeighbors: Sendable {
    func topicNeighbors(of items: [TopicItem], limit: Int) async throws -> [TopicNeighbor]
}

extension TelevisionContentLibrary: TelevisionTopicNeighbors {
    func topicNeighbors(of items: [TopicItem], limit: Int) async throws -> [TopicNeighbor] {
        try await store.topicNeighbors(of: items, limit: limit)
    }
}

extension TelevisionSharedTranscriptSearch: TelevisionTopicNeighbors {
    func topicNeighbors(of items: [TopicItem], limit: Int) async throws -> [TopicNeighbor] {
        guard let content = await Self.content() else { return [] }
        return try await content.topicNeighbors(of: items, limit: limit)
    }
}

extension PlaybackMedia {
    var supportsCaptions: Bool {
        localUrl.isFileURL && !isAudio && probe.status != .unsupported
    }

    /// The editor, transcript lookup and still generator share one millisecond timestamp.
    func captionFrame(at seconds: TimeInterval, duration: TimeInterval = 0) -> TranscriptFrame? {
        guard supportsCaptions, seconds >= 0,
              var time = Int64(exactly: (seconds * 1_000).rounded()) else { return nil }
        let length = duration > 0 ? duration : (probe.duration ?? 0)
        if let end = Int64(exactly: (length * 1_000).rounded(.up)), end > 0 {
            time = min(time, end - 1) // The end of the video is exclusive.
        }
        return TranscriptFrame(url: localUrl, milliseconds: time)
    }
}

/// Frozen when the editor opens, independent of the original search or a later seek.
struct TranscriptFrame: Identifiable, Equatable, Sendable {
    let id = UUID()
    let url: URL
    let milliseconds: Int64

    var seconds: TimeInterval { Double(milliseconds) / 1_000 }
    var timestamp: String { TelevisionSaidMatch.timestamp(seconds) }

    func transcript(in library: TelevisionContentLibrary) async throws -> CaptionTranscript? {
        guard let passage = try await library.store.captionPassage(at: url.lastPathComponent, milliseconds: milliseconds)
        else { return nil }
        return CaptionTranscript(line: passage.line, precedingLines: passage.precedingLines,
                                 followingLines: passage.followingLines)
    }
}

/// A library item whose transcript says the search, with the line that says
/// it best and when, for the search screen's Said In section.
struct TelevisionSaidMatch: Hashable, Sendable, Identifiable {
    /// How far before the line playback starts, so that the line is heard whole.
    static let lead: TimeInterval = 2

    let document: TelevisionSearchDocument
    /// The bold line of the row: an episode's written title, if it has one,
    /// or a file's title.
    let title: String?
    private let passage: TelevisionTranscriptLine
    var line: String { passage.line }
    var start: TimeInterval { TimeInterval(passage.startMilliseconds) / 1_000 }
    var end: TimeInterval { TimeInterval(passage.endMilliseconds) / 1_000 }
    var matchingLines: Int { passage.matchingLines }

    var id: String { document.id }

    var playbackStart: TimeInterval { max(0, start - Self.lead) }

    var timestamp: String { Self.timestamp(start) }

    /// "At 12:34", with how many lines match when there are others.
    var when: String {
        matchingLines > 1 ? "At \(timestamp) · \(matchingLines) lines match" : "At \(timestamp)"
    }

    init(document: TelevisionSearchDocument, line: TelevisionTranscriptLine) {
        self.document = document
        if document.fileKind == nil {
            title = document.title.isEmpty ? nil : document.title
        } else {
            title = line.title.isEmpty ? document.title : line.title
        }
        passage = line
    }

    /// 0:07, 12:34 or 1:02:03.
    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let (hours, minutes, rest) = (total / 3_600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }

    /// The lines that belong to `documents`, as matches, in the order found.
    /// A line from a file that is not among them, or that the tokens or the
    /// search's episode code rule out, is left out.
    static func matches(
        _ lines: [TelevisionTranscriptLine],
        in documents: [TelevisionSearchDocument],
        tokens: [TelevisionSearchToken],
        query: TelevisionSpokenQuery
    ) -> [TelevisionSaidMatch] {
        let byPath = Dictionary(
            documents.compactMap { document in document.localURL.map { ($0.standardizedFileURL.path, document) } },
            uniquingKeysWith: { first, _ in first }
        )
        return lines.compactMap { line in
            guard let document = byPath[line.url.standardizedFileURL.path], query.admits(document),
                  tokens.allSatisfy({ $0.matches(document) }) else { return nil }
            return TelevisionSaidMatch(document: document, line: line)
        }
    }
}

/// Search suggestions that complete the word being typed with a word said in
/// the library, under the search field.
enum TelevisionSaidWords {
    /// At most this many, after the title and series suggestions.
    static let limit = 3

    /// `text` with the word it ends with replaced by `word`; nil when `text`
    /// does not end in a letter or digit.
    static func completing(_ text: String, with word: String) -> String? {
        guard let last = text.last, last.isLetter || last.isNumber else { return nil }
        var start = text.endIndex
        while start > text.startIndex {
            let before = text.index(before: start)
            guard text[before].isLetter || text[before].isNumber else { break }
            start = before
        }
        return String(text[..<start]) + word
    }

    static func suggestions(for text: String, words: [String]) -> [TelevisionSearchSuggestion] {
        words.compactMap { word in
            guard let completion = completing(text, with: word) else { return nil }
            return TelevisionSearchSuggestion(
                id: "said:\(TelevisionSearchText.normalize(completion))", query: completion, title: completion,
                detail: "Said", reason: "In your videos and audio", hasLocalMatch: true
            )
        }
    }

    /// The title and series suggestions, then the said words that complete
    /// something new, within `limit` in all: the words keep their places and
    /// the last other suggestions give way.
    static func merge(_ suggestions: [TelevisionSearchSuggestion], said: [TelevisionSearchSuggestion],
                      limit: Int) -> [TelevisionSearchSuggestion] {
        let known = Set(suggestions.map { TelevisionSearchText.normalize($0.query) })
        let fresh = said.filter { !known.contains(TelevisionSearchText.normalize($0.query)) }.prefix(Self.limit)
        return Array(suggestions.prefix(max(0, limit - fresh.count))) + fresh
    }
}
