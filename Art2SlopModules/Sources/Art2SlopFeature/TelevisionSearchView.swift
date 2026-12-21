import LocalAnalytics
import SwiftUI
import Art2SlopModel

/// The library screen, with offline search over it: titles, series and
/// summaries, and what is said in the files that have been transcribed.
/// RootView continues to own the existing playback sheet and AVPlayer session.
@MainActor
struct TelevisionSearchView: View {
    @ObservedObject var appManager: AppManager
    let series: [TelevisionSeries]
    let episodes: [TelevisionEpisode]
    @StateObject private var search = TelevisionSearchModel(
        service: TelevisionSearchService(transcripts: TelevisionSharedTranscriptSearch())
    )
    @StateObject private var watch = TelevisionWatchSuggestionsModel(topics: TelevisionSharedTranscriptSearch())

    /// What the home screen's suggestions are read from: the library, whose
    /// files are published after its episodes, and the log.
    private var watchSources: [Int] {
        [appManager.listingRevision, appManager.mediaFiles.count, appManager.analyticsRevision]
    }

    private var request: TelevisionSearchRequest {
        let documents = episodes.map(TelevisionSearchDocument.init(episode:))
            + appManager.mediaFiles.map(TelevisionSearchDocument.init(file:))
        return TelevisionSearchRequest(query: search.query, local: documents,
                                       tokens: search.tokens, historyRevision: search.historyRevision)
    }

    var body: some View {
        let current = request
        List {
            if current.isSearching {
                if search.resolvedRequest != current {
                    HStack { ProgressView(); Text("Searching offline…") }
                } else if let failure = search.failure {
                    Text(failure)
                } else {
                    results
                }
            } else {
                TelevisionLibraryContent(appManager: appManager, series: series, episodes: episodes,
                                         suggestions: watch.suggestions)
            }
        }
        .listStyle(.grouped)
        .searchable(text: $search.query, tokens: $search.tokens,
                    prompt: "Titles, series, what's said, S01E02") { token in
            Text(token.label)
        }
        .searchSuggestions {
            if search.resolvedRequest == current {
                ForEach(search.output.suggestions) { suggestion in
                    if let token = suggestion.token {
                        suggestionRow(suggestion).searchCompletion(token)
                    } else {
                        suggestionRow(suggestion).searchCompletion(suggestion.query)
                    }
                }
            }
        }
        .onSubmit(of: .search) { search.submit(request, analytics: appManager.analytics) }
        .task(id: current) { await search.refresh(current, analytics: appManager.analytics) }
        // On the List, which is always there, rather than on the section,
        // which is absent while there is nothing to suggest.
        .task(id: watchSources) {
            await watch.refresh(analytics: appManager.analytics, episodes: episodes, files: appManager.mediaFiles)
        }
        .refreshable { await appManager.refreshLibrary() }
    }

    private func suggestionRow(_ suggestion: TelevisionSearchSuggestion) -> some View {
        VStack(alignment: .leading) {
            Text(suggestion.title)
            Text("\(suggestion.detail) · \(suggestion.reason)")
                .font(.caption).foregroundColor(.secondary)
            if suggestion.token != nil {
                Text("Add filter").font(.caption).foregroundColor(.secondary)
            }
            if !suggestion.hasLocalMatch {
                Text("Catalogue only — video not imported")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .accessibilityIdentifier("tv.search.suggestion.\(suggestion.id)")
    }

    @ViewBuilder
    private var results: some View {
        if search.output.historyUnavailable {
            Text("History is unavailable. Showing metadata-based suggestions.")
                .font(.caption).foregroundColor(.secondary)
        }
        Section("On this device (\(search.output.localCount))") {
            if search.output.local.isEmpty {
                Text("No matching videos or audio.").foregroundColor(.secondary)
            }
            ForEach(search.output.local) { document in
                Button {
                    // Resolve against the current library, not a captured index.
                    guard let media = currentMedia(for: document) else { return }
                    search.select(document, analytics: appManager.analytics)
                    switch media {
                    case let .episode(episode): appManager.startPlayback(episode)
                    case let .file(file): appManager.startPlayback(file)
                    }
                } label: {
                    row(document, catalogueOnly: false)
                }
                .contextMenu {
                    if let episode = currentMedia(for: document)?.episode {
                        ShareLink(item: TelevisionEpisodeShare(url: episode.localUrl),
                                  preview: SharePreview(episode.titleMedium)) {
                            Label("Share Episode", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .accessibilityIdentifier("tv.search.result.\(document.id)")
            }
            if search.output.localCount > search.output.local.count {
                Text("Showing the first 50 matches. Refine your search for more specific results.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        saidSection
        if !search.output.catalogue.isEmpty {
            Section("TVMaze catalogue — not imported (\(search.output.catalogueCount))") {
                ForEach(search.output.catalogue) { document in
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                row(document, catalogueOnly: true)
                                FollowShowButton(appManager: appManager, seriesName: document.series)
                                    .buttonStyle(.borderedProminent)
                                Text(document.summary)
                                if document.season != nil && document.episode != nil {
                                    Text("Import a video named \(document.series) - \(document.code).mp4 to play this episode. This catalogue is metadata only.")
                                        .font(.footnote).foregroundColor(.secondary)
                                } else {
                                    Text("This special has no numbered episode identity in the seed. It is metadata only; the existing import convention requires season and episode numbers.")
                                        .font(.footnote).foregroundColor(.secondary)
                                }
                            }.padding()
                        }
                        .navigationTitle(document.series)
                        .modifier(CloudToolbar(cloud: appManager.cloud))
                    } label: {
                        row(document, catalogueOnly: true)
                    }
                }
                if search.output.catalogueCount > search.output.catalogue.count {
                    Text("Showing the first 50 catalogue matches. Refine your search.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    /// Lines said in the files, once they are transcribed. Choosing one plays
    /// its file from just before the line.
    @ViewBuilder
    private var saidSection: some View {
        let output = search.output
        if output.transcriptsUnavailable {
            Section("Said in") {
                Text("Transcripts could not be searched. Titles and summaries still are.")
                    .font(.caption).foregroundColor(.secondary)
            }
        } else if !output.said.isEmpty {
            Section("Said in (\(output.saidCount)\(output.saidCountIsPartial ? "+" : ""))") {
                ForEach(output.said) { match in
                    Button {
                        guard let media = currentMedia(for: match.document) else { return }
                        search.select(match.document, analytics: appManager.analytics, source: .transcriptSearch)
                        appManager.startPlayback(media, from: match)
                    } label: {
                        saidRow(match)
                    }
                    .accessibilityIdentifier("tv.search.said.\(match.document.id)")
                }
                if output.saidCount > output.said.count {
                    Text("Showing the first \(output.said.count). Add a word to narrow it down.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    private func saidRow(_ match: TelevisionSaidMatch) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(match.document.detail).font(.subheadline)
            if let title = match.title { Text(title).bold() }
            Text("“\(match.line)”").font(.callout).lineLimit(3)
            Text(match.when).font(.caption).foregroundColor(.secondary)
        }
        .multilineTextAlignment(.leading).padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays from just before this line")
    }

    /// The episode or file a result names in the library as it is now.
    private func currentMedia(for document: TelevisionSearchDocument) -> PlaybackMedia? {
        guard let url = document.localURL else { return nil }
        if case let .televisionEpisodeSelection((_, currentEpisodes)) = appManager.appState,
           let episode = currentEpisodes.first(where: { $0.id == url }) {
            return .episode(episode)
        }
        return appManager.mediaFiles.first { $0.id == url }.map(PlaybackMedia.file)
    }

    private func row(_ document: TelevisionSearchDocument, catalogueOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(document.detail).font(.subheadline)
            if !document.title.isEmpty { Text(document.title).bold() }
            if !document.summary.isEmpty { Text(document.summary).lineLimit(2).font(.caption) }
            if catalogueOnly {
                Label("Not on this device", systemImage: "book.closed")
                    .font(.caption).foregroundColor(.secondary)
            }
        }.multilineTextAlignment(.leading).padding(.vertical, 4)
    }
}
