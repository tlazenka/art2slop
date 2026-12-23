import SwiftUI
import UIKit
import LocalAnalytics

@MainActor
struct HomeView: View {
    @ObservedObject var appManager: AppManager

    struct TelevisionSeriesViewable: Identifiable {
        let seriesName: String
        let episodes: [TelevisionEpisode]
        let televisionSeries: TelevisionSeries?

        var id: String { seriesName }
    }

    struct TelevisionSeasonViewable: Identifiable {
        let seasonNumber: Int
        let episodes: [TelevisionEpisode]
        let seriesName: String

        var id: Int { seasonNumber }
    }

    var body: some View {
        switch appManager.appState {
        case let .televisionEpisodeSelection((series, episodes)):
            TelevisionSearchView(appManager: appManager, imports: appManager.imports, series: series, episodes: episodes)
        case .loading:
            ActivityIndicatorView(text: "Loading library…")
        }
    }
}

extension HomeView {
    /// Reserve the same icon space while the local frame loads, scaled with the row text.
    private struct LibraryIcon: View {
        let artwork: URL?
        let fallback: String
        @ScaledMetric(relativeTo: .body) var size: CGFloat = 32

        var body: some View {
            Group {
                if let artwork {
                    TelevisionArtworkView(url: artwork)
                } else {
                    Image(systemName: fallback).foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }

    struct TelevisionSeriesView: View {
        let televisionSeriesViewable: TelevisionSeriesViewable

        var body: some View {
            Label {
                Text(televisionSeriesViewable.seriesName)
            } icon: {
                LibraryIcon(artwork: televisionSeriesViewable.televisionSeries?.artworkUrl, fallback: "tv")
            }
        }
    }

    struct TelevisionSeasonsView: View {
        @ObservedObject var appManager: AppManager
        let televisionSeriesViewable: TelevisionSeriesViewable

        private var seasons: [TelevisionSeasonViewable] {
            Dictionary(grouping: televisionSeriesViewable.episodes, by: \.seasonNumber)
                .map { season, episodes in
                    TelevisionSeasonViewable(seasonNumber: season, episodes: episodes,
                                             seriesName: televisionSeriesViewable.seriesName)
                }
                .sorted { $0.seasonNumber < $1.seasonNumber }
        }

        var body: some View {
            List {
                FollowShowButton(appManager: appManager, seriesName: televisionSeriesViewable.seriesName)
                ForEach(seasons) { televisionSeason in
                    NavigationLink {
                        TelevisionEpisodesView(appManager: appManager, televisionSeasonViewable: televisionSeason)
                    } label: {
                        TelevisionSeasonView(televisionSeasonViewable: televisionSeason)
                    }
                }
            }
            .listStyle(.grouped)
            .navigationTitle(televisionSeriesViewable.seriesName)
            .modifier(CloudToolbar(cloud: appManager.cloud))
        }
    }

    struct TelevisionSeasonView: View {
        let televisionSeasonViewable: TelevisionSeasonViewable

        var body: some View {
            Label {
                Text("Season \(televisionSeasonViewable.seasonNumber)")
            } icon: {
                LibraryIcon(artwork: televisionSeasonViewable.episodes.first?.probe.artworkUrl, fallback: "rectangle.stack")
            }
        }
    }

    struct TelevisionEpisodesView: View {
        @ObservedObject var appManager: AppManager
        let televisionSeasonViewable: TelevisionSeasonViewable
        var body: some View {
            List(televisionSeasonViewable.episodes) { episode in
                Button {
                    appManager.startPlayback(episode)
                } label: {
                    TelevisionEpisodeView(televisionEpisode: episode)
                }
                .contextMenu {
                    ShareLink(item: TelevisionEpisodeShare(url: episode.localUrl),
                              preview: SharePreview(episode.titleMedium)) {
                        Label("Share Episode", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .listStyle(.grouped)
            .navigationTitle("\(televisionSeasonViewable.seriesName), Season \(televisionSeasonViewable.seasonNumber)")
            .modifier(CloudToolbar(cloud: appManager.cloud))
        }
    }

    struct TelevisionEpisodeView: View {
        let televisionEpisode: TelevisionEpisode

        var body: some View {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(televisionEpisode.titleShort)  \(televisionEpisode.title ?? "")")
                        .bold()
                        .lineLimit(2)
                    if let summary = televisionEpisode.summaryWithoutMarkup, !summary.isEmpty {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                    }
                    if televisionEpisode.probe.status == .unsupported {
                        Text("This file can't be played.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
            } icon: {
                LibraryIcon(artwork: televisionEpisode.probe.artworkUrl, fallback: "play.rectangle")
            }
        }
    }

    struct VideoPlayerView: View {
        @ObservedObject var appManager: AppManager
        @State private var editingFrame: TranscriptFrame?

        var body: some View {
            TelevisionNavigationView(
                cloud: appManager.cloud,
                showCloudNotices: appManager.isPlaybackPresented && appManager.featurePrompt == nil && editingFrame == nil
            ) {
                content
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if let media = appManager.videoState.playingMedia, media.supportsCaptions {
                            ToolbarItem(placement: .topBarLeading) {
                                CaptionFrameButton(media: media, playback: appManager.playback) { frame in
                                    appManager.onUserInteraction(context: .playingVideo)
                                    editingFrame = frame
                                }
                                .id(media.id)
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: appManager.stopPlayback)
                        }
                    }
            }
            .sheet(item: $editingFrame) { frame in
                TranscriptCaptionEditor(frame: frame).id(frame.id)
            }
            .onChange(of: appManager.playbackRequest) { _, _ in editingFrame = nil }
            .onChange(of: appManager.videoState.playingMedia?.id) { _, _ in editingFrame = nil }
            .modifier(FeaturePromptPresenter(
                appManager: appManager, inPlayer: true,
                isBlocked: editingFrame != nil, onSaveUsername: appManager.cloud.saveUsername
            ))
        }

        @ViewBuilder
        private var content: some View {
            switch appManager.videoState {
            case let .playingTelevisionEpisode(episode):
                VideoView(appManager: appManager)
                    .navigationTitle(episode.titleMedium)
            case let .playingMediaFile(file):
                VideoView(appManager: appManager)
                    .navigationTitle(file.title)
            case .loading:
                ActivityIndicatorView(text: "Loading…")
            case let .error(error):
                ContentUnavailableView {
                    Label("Couldn’t load the next item", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    if !appManager.playHistory.isEmpty {
                        Button("Replay", action: appManager.onReplayRequest)
                    }
                }
            case .finished:
                ContentUnavailableView {
                    Label("Playback finished", systemImage: "checkmark.circle")
                } actions: {
                    Button("Replay", systemImage: "arrow.counterclockwise", action: appManager.onReplayRequest)
                }
            }
        }
    }
}
