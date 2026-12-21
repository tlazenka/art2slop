import Foundation
import LocalAnalytics
import Art2SlopWrapped
import Art2SlopModel

protocol TelevisionSearchProviding: Sendable {
    func search(_ request: TelevisionSearchRequest, analytics: LocalAnalytics?) async throws -> TelevisionSearchOutput
}

/// Disk decoding, index construction and matching stay outside the UI actor.
/// Retained per search model, so the index is built once per library listing.
/// Titles, series and summaries are matched in memory; what is said comes
/// from the transcript search, when there is one.
actor TelevisionSearchService: TelevisionSearchProviding {
    /// Said In shows this many items at most.
    static let saidLimit = 20
    /// Lines are asked for in this many items, before tokens filter them.
    static let transcriptLimit = 200
    /// Suggestions under the search field, as TelevisionSearchIndex gives them.
    static let suggestionLimit = 8

    private var catalogue: [TelevisionSearchDocument]?
    private let loadCatalogue: @Sendable () -> [TelevisionSearchDocument]
    private let transcripts: (any TelevisionTranscriptSearching)?
    /// The log's SQL, for earlier searches; loaded on first use.
    private var logQueries: TelevisionWrappedQueries?
    private var previousLocal: [TelevisionSearchDocument]?
    private var index: TelevisionSearchIndex?

    /// No catalogue ships with the app any more: search covers the library.
    /// Without `transcripts`, nothing is searched for in what is said.
    init(loadCatalogue: @escaping @Sendable () -> [TelevisionSearchDocument] = { [] },
         transcripts: (any TelevisionTranscriptSearching)? = nil) {
        self.loadCatalogue = loadCatalogue
        self.transcripts = transcripts
    }

    func search(_ request: TelevisionSearchRequest, analytics: LocalAnalytics?) async throws -> TelevisionSearchOutput {
        try Task.checkCancellation()
        if catalogue == nil { catalogue = loadCatalogue() }
        if index == nil || previousLocal != request.local {
            index = TelevisionSearchIndex(local: request.local, catalogue: catalogue ?? [])
            previousLocal = request.local
        }
        // Capture the immutable index before awaiting another actor. A newer
        // request may replace the cached index while this request is suspended.
        guard let capturedIndex = index else { return TelevisionSearchOutput() }
        var signals = TelevisionSearchSignals()
        var unavailable = false
        let now = Date()
        if let analytics {
            let since = now.addingTimeInterval(-90 * 86400)
            do {
                // Earlier searches come from suggest_searches.sql, which also
                // says whether each found something said.
                if logQueries == nil { logQueries = try TelevisionWrappedQueries() }
                let searches = try await logQueries?.searchHistory(from: analytics, now: now, calendar: .current) ?? []
                let plays = try await analytics.parameterUsage(
                    event: TrackingEvent.Name.playEpisode.rawValue,
                    parameter: TrackingEvent.Key.seriesName.rawValue, since: since
                )
                signals.searches = searches.map {
                    .init(value: $0.term, count: $0.uses, lastUsed: $0.lastUsedAt, foundSaid: $0.foundSaid == true)
                }
                signals.series = plays.map { .init(value: $0.value, count: $0.count, lastUsed: $0.lastOccurredAt) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Search remains available even if analytics is unavailable.
                unavailable = true
            }
        }
        try Task.checkCancellation()
        var result = try capturedIndex.search(request.query, tokens: request.tokens, signals: signals, now: now)
        result.historyUnavailable = unavailable
        if let transcripts, let spoken = TelevisionSearchIndex.spokenQuery(request.query) {
            do {
                let lines = try await transcripts.lines(matching: spoken.text, limit: Self.transcriptLimit)
                try Task.checkCancellation()
                let said = TelevisionSaidMatch.matches(lines, in: request.local, tokens: request.tokens, query: spoken)
                result.said = Array(said.prefix(Self.saidLimit))
                result.saidCount = said.count
                result.saidCountIsPartial = lines.count >= Self.transcriptLimit
                // Words said that complete the one being typed, where nothing
                // narrows the search to part of the library. Failing to find
                // them costs only those suggestions.
                if request.tokens.isEmpty, spoken.season == nil, spoken.episode == nil {
                    let words = (try? await transcripts.words(completing: request.query,
                                                              limit: TelevisionSaidWords.limit)) ?? []
                    try Task.checkCancellation()
                    result.suggestions = TelevisionSaidWords.merge(
                        result.suggestions, said: TelevisionSaidWords.suggestions(for: request.query, words: words),
                        limit: Self.suggestionLimit
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Titles and summaries are still searched without the store.
                result.transcriptsUnavailable = true
            }
        }
        return result
    }
}

extension TelevisionSearchDocument {
    init(episode: TelevisionEpisode) {
        self.init(id: "file:\(episode.id.absoluteString)", series: episode.seriesName,
                  season: episode.seasonNumber, episode: episode.episodeNumber,
                  title: episode.title ?? "", summary: episode.summary ?? "", localURL: episode.localUrl)
    }

    /// A plain video or audio file, found by its title.
    init(file: TelevisionMediaFile) {
        self.init(id: "media:\(file.id.absoluteString)", series: "", season: nil, episode: nil,
                  title: file.title, summary: "", localURL: file.localUrl, fileKind: file.kind)
    }
}
