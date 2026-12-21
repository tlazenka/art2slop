import Combine
import Foundation
import LocalAnalytics
import Art2SlopModel

@MainActor
final class TelevisionSearchModel: ObservableObject {
    @Published var query = ""
    @Published var tokens: [TelevisionSearchToken] = []
    @Published private(set) var output = TelevisionSearchOutput()
    @Published private(set) var resolvedRequest: TelevisionSearchRequest?
    @Published private(set) var historyRevision = 0
    @Published private(set) var failure: String?

    private let service: any TelevisionSearchProviding
    private let debounceNanoseconds: UInt64
    private var generation = UUID()
    private var eventTask: Task<Void, Never>?

    init(service: any TelevisionSearchProviding = TelevisionSearchService(),
         debounceNanoseconds: UInt64 = 150_000_000) {
        self.service = service
        self.debounceNanoseconds = debounceNanoseconds
    }

    /// .task(id:) includes both text and tokens, as well as metadata/history.
    /// Cancellation plus identity checks reject obsolete text OR token results.
    func refresh(_ request: TelevisionSearchRequest, analytics: LocalAnalytics?) async {
        generation = UUID()
        let current = generation
        failure = nil
        do {
            if !request.query.isEmpty && debounceNanoseconds > 0 {
                try await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            let value = try await service.search(request, analytics: analytics)
            guard !Task.isCancelled, generation == current else { return }
            output = value
            resolvedRequest = request
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == current else { return }
            output = TelevisionSearchOutput()
            resolvedRequest = request
            failure = "Search could not finish. Try changing the search text."
        }
    }

    func submit(_ request: TelevisionSearchRequest, analytics: LocalAnalytics?) {
        let term = request.historyText
        guard !TelevisionSearchText.normalize(term).isEmpty, let analytics else { return }
        // Native searchCompletion edits bindings; it has no acceptance callback.
        // Do not infer selection from text equality or onChange. Record actual
        // onSubmit events only, regardless of how the person built the query.
        let results = resolvedRequest == request ? output : nil
        enqueue(.search(
            searchTerm: term, tokenCount: Set(request.tokens).count,
            queryTruncated: term.count > TrackingEvent.stringLimit ? 1 : nil,
            resultCount: results?.localCount, catalogResultCount: results?.catalogueCount,
            transcriptResultCount: results?.saidCount
        ), in: analytics)
    }

    /// Records a result the person chose. `source` is library_search for a
    /// match on titles and summaries, transcript_search for a line said.
    func select(_ document: TelevisionSearchDocument, analytics: LocalAnalytics?,
                source: TrackingEvent.Source = .librarySearch) {
        guard document.localURL != nil, let analytics else { return }
        let request = TelevisionSearchRequest(query: query, local: [], tokens: tokens)
        let isEpisode = document.fileKind == nil
        enqueue(.selectContent(
            source: source, contentType: isEpisode ? .episode : .media,
            itemID: document.completion, seriesName: isEpisode ? document.series : nil,
            searchTerm: request.historyText, tokenCount: Set(tokens).count
        ), in: analytics)
    }

    /// Test/teardown barrier for already accepted analytics writes. Finite writes
    /// may finish after the view disappears; they do not retain the view/model.
    func flushEvents() async { await eventTask?.value }

    private func enqueue(_ event: TrackingEvent, in analytics: LocalAnalytics) {
        let previous = eventTask
        eventTask = Task { [weak self] in
            await previous?.value
            do {
                try await analytics.logTelevisionEvent(event)
                self?.historyRevision += 1
            } catch {
                // Do not print queries/paths; analytics cannot block playback.
                NSLog("Search analytics could not be stored.")
            }
        }
    }
}
