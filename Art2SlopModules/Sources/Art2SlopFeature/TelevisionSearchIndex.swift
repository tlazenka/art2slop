import Foundation
import Art2SlopSharing

/// Value-only search input. A catalogue URL is never a playback URL.
struct TelevisionSearchDocument: Hashable, Sendable, Identifiable {
    let id: String
    let series: String
    let season: Int?
    let episode: Int?
    var title: String
    var summary: String
    let localURL: URL?
    /// Set for a plain video or audio file, which has no series or numbers.
    var fileKind: TelevisionMediaKind? = nil

    var code: String {
        guard let season, let episode else { return "Special" }
        return String(format: "S%02dE%02d", season, episode)
    }

    /// "Show · S01E02" for an episode; "Video" or "Audio" for a plain file.
    var detail: String {
        switch fileKind {
        case .video: return "Video"
        case .audio: return "Audio"
        case nil: return "\(series) · \(code)"
        }
    }

    var completion: String {
        if fileKind != nil { return title }
        return season != nil && episode != nil ? "\(series) \(code)" : "\(series) \(title)"
    }

    var episodeKey: String? {
        guard let season, let episode else { return nil }
        return "\(TelevisionSearchText.normalize(series))|\(season)|\(episode)"
    }
}

struct TelevisionSearchSignal: Sendable {
    let value: String
    let count: Int
    let lastUsed: Date
    /// An earlier search whose latest run found something said. It stays a
    /// suggestion when no title or summary matches it.
    var foundSaid = false
}

struct TelevisionSearchSignals: Sendable {
    var searches: [TelevisionSearchSignal] = []
    var series: [TelevisionSearchSignal] = []
}

struct TelevisionSearchSuggestion: Identifiable, Equatable, Sendable {
    let id: String
    let query: String
    let title: String
    let detail: String
    let reason: String
    let hasLocalMatch: Bool
    // Metadata supplies typed completions; history/specials can remain text.
    var token: TelevisionSearchToken? = nil
}

struct TelevisionSearchOutput: Sendable {
    var local: [TelevisionSearchDocument] = []
    var catalogue: [TelevisionSearchDocument] = []
    var localCount = 0
    var catalogueCount = 0
    /// Items whose transcript says the search, each with its best line.
    var said: [TelevisionSaidMatch] = []
    var saidCount = 0
    /// The transcript search stopped at its limit, so there may be more.
    var saidCountIsPartial = false
    var suggestions: [TelevisionSearchSuggestion] = []
    var historyUnavailable = false
    var transcriptsUnavailable = false
}

/// A deterministic in-memory index for a small bundled catalogue. Search does
/// not access the network, mutate metadata, or include analytics as documents.
struct TelevisionSearchIndex: Sendable {
    private struct Indexed: Sendable {
        let document: TelevisionSearchDocument
        let series: String
        let title: String
        let summary: String

        init(_ document: TelevisionSearchDocument) {
            self.document = document
            series = TelevisionSearchText.normalize(document.series)
            title = TelevisionSearchText.normalize(document.title)
            summary = TelevisionSearchText.normalize(document.summary)
        }
    }

    private struct Query {
        var season: Int?
        var episode: Int?
        var terms: [String]
        let normalized: String

        init(_ raw: String) {
            var remaining = raw.folding(options: [.caseInsensitive, .widthInsensitive],
                                        locale: Locale(identifier: "en_US_POSIX"))
            // An episode identifier is a constraint, not a loose substring:
            // S01E02 must not match S01E020. Other terms remain literal text.
            let patterns = [#"\bs(\d+)\s*:?\s*e(\d+)\b"#,
                            #"\b(\d+)x(\d+)\b"#,
                            #"\bseason\s+(\d+)(?:\s+episode\s+(\d+))?\b"#]
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: remaining, range: NSRange(remaining.startIndex..., in: remaining)),
                      let seasonRange = Range(match.range(at: 1), in: remaining),
                      let season = Int(remaining[seasonRange]) else { continue }
                self.season = season
                if match.numberOfRanges > 2, let range = Range(match.range(at: 2), in: remaining) {
                    episode = Int(remaining[range])
                }
                if let range = Range(match.range, in: remaining) { remaining.replaceSubrange(range, with: " ") }
                break
            }
            normalized = TelevisionSearchText.normalize(remaining)
            terms = normalized.split(separator: " ").map(String.init)
        }

        func score(_ item: Indexed) -> Int? {
            if let season, item.document.season != season { return nil }
            if let episode, item.document.episode != episode { return nil }
            guard terms.allSatisfy({ item.series.contains($0) || item.title.contains($0) || item.summary.contains($0) }) else {
                return nil
            }
            if terms.isEmpty { return 4 }
            if normalized == item.series || normalized == item.title { return 4 }
            if item.series.hasPrefix(normalized) || item.title.hasPrefix(normalized) { return 3 }
            if terms.allSatisfy({ item.series.contains($0) || item.title.contains($0) }) { return 2 }
            return 1
        }
    }

    private let items: [Indexed]

    init(local: [TelevisionSearchDocument], catalogue: [TelevisionSearchDocument]) {
        let orderedCatalogue = catalogue.sorted { $0.id < $1.id }
        let byEpisode = Dictionary(orderedCatalogue.compactMap { doc in
            doc.episodeKey.map { ($0, doc) }
        }, uniquingKeysWith: { first, _ in first })
        let localKeys = Set(local.compactMap(\.episodeKey))
        var seen = Set<String>()
        var documents = local.sorted(by: Self.before).compactMap { original -> TelevisionSearchDocument? in
            guard original.localURL != nil, seen.insert(original.id).inserted else { return nil }
            var doc = original
            if let key = doc.episodeKey, let seed = byEpisode[key] {
                if doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { doc.title = seed.title }
                if doc.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { doc.summary = seed.summary }
            }
            doc.summary = TelevisionSearchText.plainText(doc.summary)
            return doc
        }
        documents += orderedCatalogue.compactMap { original in
            guard original.localURL == nil, seen.insert(original.id).inserted,
                  original.episodeKey.map({ !localKeys.contains($0) }) ?? true else { return nil }
            var doc = original
            doc.summary = TelevisionSearchText.plainText(doc.summary)
            return doc
        }
        items = documents.map(Indexed.init)
    }

    func search(_ text: String, tokens: [TelevisionSearchToken] = [], signals: TelevisionSearchSignals = .init(),
                now: Date = Date(), resultLimit: Int = 50, suggestionLimit: Int = 8) throws -> TelevisionSearchOutput {
        try Task.checkCancellation()
        let query = Query(text)
        let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !blank && query.terms.isEmpty && query.season == nil && query.episode == nil {
            return TelevisionSearchOutput()
        }
        // Filter fields before scoring text. Do not flatten tokens into a text
        // query: a series chip must not also match another episode's summary.
        let eligible = items.filter { item in tokens.allSatisfy { $0.matches(item.document) } }
        var matches: [(Indexed, Int)] = []
        for item in eligible {
            try Task.checkCancellation()
            if let score = query.score(item) { matches.append((item, score)) }
        }
        matches.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            return Self.before(a.0.document, b.0.document)
        }
        let local = matches.map { $0.0.document }.filter { $0.localURL != nil }
        let catalogue = matches.map { $0.0.document }.filter { $0.localURL == nil }
        var output = TelevisionSearchOutput(
            local: Array(local.prefix(max(0, resultLimit))),
            catalogue: Array(catalogue.prefix(max(0, resultLimit))),
            localCount: local.count, catalogueCount: catalogue.count
        )
        struct Candidate {
            let query: String
            let title: String
            let detail: String
            let series: String
            var local: Bool
            var relevance: Int
            var token: TelevisionSearchToken? = nil
        }
        let selected = Set(tokens)
        let selectedText = Set(tokens.map { TelevisionSearchText.normalize($0.label) })
        var candidates: [String: Candidate] = [:]
        func add(_ candidate: Candidate) {
            let key = TelevisionSearchText.normalize(candidate.query)
            guard !key.isEmpty, !selectedText.contains(key) else { return }
            if let token = candidate.token, selected.contains(token) { return }
            if var previous = candidates[key] {
                previous.local = previous.local || candidate.local
                previous.relevance = max(previous.relevance, candidate.relevance)
                candidates[key] = previous
            } else { candidates[key] = candidate }
        }
        // Build all series candidates first. Empty input has useful cold-start
        // suggestions even before there is any search or playback history.
        for item in eligible {
            let seriesItem = Indexed(.init(id: item.series, series: item.document.series, season: nil,
                                           episode: nil, title: "", summary: "", localURL: nil))
            if let score = query.score(seriesItem) {
                add(Candidate(query: item.document.series, title: item.document.series,
                              detail: "Series", series: item.series,
                              local: item.document.localURL != nil, relevance: score,
                              token: .series(item.document.series)))
            }
        }
        // A selected series naturally offers native season chips. Once a
        // numeric filter is selected, offer compatible numbered episode chips.
        if blank && !tokens.isEmpty && !tokens.contains(where: \.hasEpisodeConstraint) {
            for (item, score) in matches {
                guard let season = item.document.season else { continue }
                add(Candidate(query: "season \(season)", title: "Season \(season)",
                              detail: item.document.series, series: item.series,
                              local: item.document.localURL != nil, relevance: score,
                              token: .season(season)))
            }
        }
        if !blank || tokens.contains(where: \.hasEpisodeConstraint) {
            for (item, score) in matches {
                let token: TelevisionSearchToken?
                if let season = item.document.season, let episode = item.document.episode {
                    token = .episode(series: item.document.series, season: season, episode: episode)
                } else {
                    token = nil // A numberless special has no importable identity.
                }
                add(Candidate(query: item.document.completion,
                              title: item.document.title.isEmpty ? item.document.code : item.document.title,
                              detail: item.document.detail, series: item.series,
                              local: item.document.localURL != nil, relevance: score, token: token))
            }
        }
        let searches = Self.scores(signals.searches, now: now)
        let plays = Self.scores(signals.series, now: now)
        for signal in signals.searches.sorted(by: { $0.value < $1.value }) {
            try Task.checkCancellation()
            let key = TelevisionSearchText.normalize(signal.value)
            guard !key.isEmpty, searches[key, default: 0] > 0,
                  blank || query.terms.allSatisfy({ key.contains($0) }) else { continue }
            let historyQuery = Query(signal.value)
            let historyMatches = eligible.filter { historyQuery.score($0) != nil }
            // No stale or deleted-only suggestions, except what was found said.
            guard !historyMatches.isEmpty || signal.foundSaid else { continue }
            // If the input has an explicit episode constraint, do not offer an
            // unrelated historical query just because its free-text terms match.
            if query.season != nil || query.episode != nil {
                guard historyQuery.season == query.season, historyQuery.episode == query.episode else { continue }
            }
            add(Candidate(query: signal.value, title: signal.value, detail: "Search again", series: "",
                          local: signal.foundSaid || historyMatches.contains { $0.document.localURL != nil },
                          relevance: blank || key == query.normalized ? 4 : (key.hasPrefix(query.normalized) ? 3 : 2)))
        }
        let ranked = candidates.map { key, candidate -> (TelevisionSearchSuggestion, Int, Int) in
            let recentScore = searches[key, default: 0]
            let playScore = plays[candidate.series, default: 0]
            let reason = recentScore > 0 ? "Searched before" : playScore > 0 ? "Played before" :
                candidate.local ? "In your library" : "Bundled TVMaze"
            return (TelevisionSearchSuggestion(id: key, query: candidate.query, title: candidate.title,
                                              detail: candidate.detail, reason: reason,
                                              hasLocalMatch: candidate.local, token: candidate.token),
                    candidate.relevance, recentScore * 2 + playScore)
        }.sorted { a, b in
            // Personalization breaks ties; it cannot hide a better text match
            // or make an unavailable catalogue hit outrank an equal local hit.
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.hasLocalMatch != b.0.hasLocalMatch { return a.0.hasLocalMatch }
            if a.2 != b.2 { return a.2 > b.2 }
            return a.0.id < b.0.id
        }
        output.suggestions = Array(ranked.prefix(max(0, suggestionLimit)).map(\.0))
        return output
    }

    /// The words of a search that are not an episode code, for searching
    /// what is said, with the episode the code names; nil when no words are
    /// left. "s01e02 coffee" looks for coffee in that episode.
    static func spokenQuery(_ text: String) -> TelevisionSpokenQuery? {
        let query = Query(text)
        guard !query.terms.isEmpty else { return nil }
        return TelevisionSpokenQuery(text: query.terms.joined(separator: " "), season: query.season,
                                     episode: query.episode)
    }

    private static func scores(_ signals: [TelevisionSearchSignal], now: Date) -> [String: Int] {
        var result: [String: Int] = [:]
        for signal in signals where signal.count > 0 {
            let age = max(0, now.timeIntervalSince(signal.lastUsed))
            guard age <= 90 * 86400 else { continue }
            let recency = age <= 86400 ? 12 : age <= 7 * 86400 ? 8 : age <= 30 * 86400 ? 4 : 0
            let key = TelevisionSearchText.normalize(signal.value)
            result[key, default: 0] = max(result[key, default: 0], min(signal.count, 20) * 2 + recency)
        }
        return result
    }

    private static func before(_ a: TelevisionSearchDocument, _ b: TelevisionSearchDocument) -> Bool {
        let left = TelevisionSearchText.normalize(a.series), right = TelevisionSearchText.normalize(b.series)
        if left != right { return left < right }
        if a.season != b.season { return (a.season ?? Int.max) < (b.season ?? Int.max) }
        if a.episode != b.episode { return (a.episode ?? Int.max) < (b.episode ?? Int.max) }
        if a.title != b.title { return a.title < b.title }
        return a.id < b.id
    }
}

/// A search as the transcript search takes it: its words, and any episode
/// its code names, which matches must be from.
struct TelevisionSpokenQuery: Equatable, Sendable {
    let text: String
    let season: Int?
    let episode: Int?

    func admits(_ document: TelevisionSearchDocument) -> Bool {
        (season.map { document.season == $0 } ?? true) && (episode.map { document.episode == $0 } ?? true)
    }
}

/// Punctuation is a word boundary; quotes, percent signs and SQL syntax have
/// no special interpretation. Search does not execute user-authored SQL/regex.
enum TelevisionSearchText {
    static func normalize(_ text: String) -> String {
        let folded = plainText(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                            locale: Locale(identifier: "en_US_POSIX"))
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    static func plainText(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, value) in [("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"),
                                ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
