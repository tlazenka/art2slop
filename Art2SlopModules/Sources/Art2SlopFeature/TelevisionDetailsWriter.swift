import Foundation
import NaturalLanguage
import Art2SlopCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A transcript as the details step reads it.
struct TelevisionTranscriptText: Sendable {
    /// The scan's title: the file's name without its extension.
    var title: String
    var seriesName: String?
    /// BCP-47.
    var locale: String
    var segments: [TranscriptSegment]

    var text: String { segments.map(\.text).joined(separator: " ") }
    var wordCount: Int { segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }
}

/// What the details step wrote, and how.
struct TelevisionWrittenDetails: Equatable, Sendable {
    var details: MediaDetails
    var model: MediaDetails.Model
}

protocol TelevisionDetailsWriting: Sendable {
    func write(_ transcript: TelevisionTranscriptText) async throws -> TelevisionWrittenDetails
}

/// Details on the device, in the transcript's language: Apple Intelligence
/// writes a title, a summary, a fun fact and topics where its on-device model
/// is available (iOS 26 and later). Otherwise, or when it declines, the
/// summary is the transcript's most telling sentences, with no title. Names
/// of people, places and organizations always come from NaturalLanguage.
struct TelevisionDetailsWriter: TelevisionDetailsWriting {
    func write(_ transcript: TelevisionTranscriptText) async throws -> TelevisionWrittenDetails {
        let names = TelevisionExtractiveDetails.names(in: transcript.text)
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), TelevisionModelDetails.isAvailable {
            do {
                var details = try await TelevisionModelDetails().write(transcript)
                details.keywords = TelevisionExtractiveDetails.merge(names: names, topics: details.keywords)
                return TelevisionWrittenDetails(details: details, model: .foundationModels)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A guardrail, an unsupported language or a full context:
                // the extractive details stand in.
            }
        }
        #endif
        try Task.checkCancellation()
        var details = TelevisionExtractiveDetails.write(transcript)
        details.keywords = TelevisionExtractiveDetails.merge(names: names, topics: details.keywords)
        return TelevisionWrittenDetails(details: details, model: .extractive)
    }
}

/// Details from the transcript's own words, with NaturalLanguage.
enum TelevisionExtractiveDetails {
    /// The summary: up to three sentences, in their order, that use the
    /// transcript's most frequent content words the most; and frequent nouns
    /// as topics. No title: the screens fall back to season and episode.
    static func write(_ transcript: TelevisionTranscriptText) -> MediaDetails {
        let text = transcript.text
        let frequencies = contentWordCounts(in: text)
        let sentences = Self.sentences(in: text)
        let scored = sentences.enumerated().compactMap { index, sentence -> (Int, String, Double)? in
            let words = contentWords(in: sentence)
            let length = sentence.split(whereSeparator: \.isWhitespace).count
            guard length >= 5, length <= 40, !words.isEmpty else { return nil }
            let score = words.reduce(0.0) { $0 + Double(frequencies[$1] ?? 0) } / Double(words.count).squareRoot()
            return (index, sentence, score)
        }
        let chosen = scored.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }.prefix(3).sorted { $0.0 < $1.0 }
        var abstract = chosen.map { $0.1 }.joined(separator: " ")
        if abstract.isEmpty { abstract = sentences.prefix(2).joined(separator: " ") }
        if abstract.count > 600 { abstract = String(abstract.prefix(597)).trimmingCharacters(in: .whitespaces) + "…" }
        let nouns = Self.nouns(in: text)
        let topics = frequencies
            .filter { $0.key.count >= 4 && $0.value >= 2 && nouns.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5)
        let top = Double(topics.first?.value ?? 1)
        return MediaDetails(
            abstract: abstract.isEmpty ? nil : abstract,
            keywords: topics.map { MediaKeyword(keyword: $0.key, kind: .topic, weight: Double($0.value) / top) }
        )
    }

    static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map {
            text[$0].trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    /// Lowercased nouns, verbs and adjectives of three letters or more.
    static func contentWords(in text: String) -> [String] {
        words(in: text, classes: [.noun, .verb, .adjective])
    }

    static func nouns(in text: String) -> Set<String> {
        Set(words(in: text, classes: [.noun]))
    }

    static func contentWordCounts(in text: String) -> [String: Int] {
        contentWords(in: text).reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private static func words(in text: String, classes: Set<NLTag>) -> [String] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        var words: [String] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitPunctuation, .omitWhitespace, .omitOther]) { tag, range in
            if let tag, classes.contains(tag) {
                let word = text[range].lowercased()
                if word.count >= 3 { words.append(word) }
            }
            return true
        }
        return words
    }

    /// People, places and organizations the transcript names, by how often.
    static func names(in text: String) -> [MediaKeyword] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var counts: [String: (MediaKeyword.Kind, Int)] = [:]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            let kind: MediaKeyword.Kind?
            switch tag {
            case .personalName?: kind = .person
            case .placeName?: kind = .place
            case .organizationName?: kind = .organization
            default: kind = nil
            }
            if let kind {
                let name = String(text[range])
                counts[name, default: (kind, 0)].1 += 1
            }
            return true
        }
        let top = Double(counts.values.map { $0.1 }.max() ?? 1)
        return counts
            .sorted { $0.value.1 != $1.value.1 ? $0.value.1 > $1.value.1 : $0.key < $1.key }
            .prefix(6)
            .map { MediaKeyword(keyword: $0.key, kind: $0.value.0, weight: Double($0.value.1) / top) }
    }

    /// Names first, then topics a name does not already cover, eight at most.
    static func merge(names: [MediaKeyword], topics: [MediaKeyword]) -> [MediaKeyword] {
        var seen = Set(names.map { $0.keyword.lowercased() })
        var merged = names
        for topic in topics where seen.insert(topic.keyword.lowercased()).inserted {
            merged.append(topic)
        }
        return Array(merged.prefix(8))
    }
}

#if canImport(FoundationModels)
/// Apple Intelligence's on-device model. A transcript longer than its context
/// is summarized in parts first, and the details are written from those notes.
@available(iOS 26.0, *)
struct TelevisionModelDetails {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Words per part: well inside the model's context with the instructions.
    static let wordsPerPart = 1_200

    func write(_ transcript: TelevisionTranscriptText) async throws -> MediaDetails {
        let parts = Self.parts(of: transcript.segments.map(\.text), wordsPerPart: Self.wordsPerPart)
        var notes: [String] = []
        if parts.count <= 1 {
            notes = parts
        } else {
            for part in parts {
                try Task.checkCancellation()
                let session = LanguageModelSession(instructions: """
                    You take notes on one part of the transcript of a video. In three or four plain \
                    sentences, say what happens or is talked about. Use only the transcript.
                    """)
                notes.append(try await session.respond(to: part).content)
            }
        }
        try Task.checkCancellation()
        let session = LanguageModelSession(instructions: """
            You write the details a media library shows for a video, from its transcript or from notes \
            on it. Use only what they say, in the same language. Never invent names or events.
            """)
        var prompt = "Title of the file: \(transcript.title)\n"
        if let series = transcript.seriesName { prompt += "Series: \(series)\n" }
        prompt += "\n" + notes.joined(separator: "\n\n")
        let written = try await session.respond(to: prompt, generating: TelevisionGeneratedDetails.self).content
        return MediaDetails(
            title: written.title,
            abstract: written.summary,
            funFact: written.funFact,
            keywords: written.topics.prefix(5).enumerated().map { index, topic in
                MediaKeyword(keyword: topic, kind: .topic, weight: 1 / Double(index + 1))
            }
        )
    }

    /// Consecutive lines, at most `wordsPerPart` words each.
    static func parts(of lines: [String], wordsPerPart: Int) -> [String] {
        var parts: [String] = []
        var current: [String] = []
        var words = 0
        for line in lines {
            let count = line.split(whereSeparator: \.isWhitespace).count
            if words + count > wordsPerPart, !current.isEmpty {
                parts.append(current.joined(separator: " "))
                current.removeAll()
                words = 0
            }
            current.append(line)
            words += count
        }
        if !current.isEmpty { parts.append(current.joined(separator: " ")) }
        return parts
    }
}

@available(iOS 26.0, *)
@Generable
struct TelevisionGeneratedDetails {
    @Guide(description: "A title for the video, at most eight words, without quotation marks")
    var title: String
    @Guide(description: "Two or three sentences on what happens or is talked about")
    var summary: String
    @Guide(description: "One surprising or amusing fact from the video, in one sentence")
    var funFact: String
    @Guide(description: "Up to five topics it is about, each one to three words")
    var topics: [String]
}
#endif
