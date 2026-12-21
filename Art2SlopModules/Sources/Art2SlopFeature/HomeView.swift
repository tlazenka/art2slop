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
            TelevisionSearchView(appManager: appManager, series: series, episodes: episodes)
        case .loading:
            ActivityIndicatorView(text: "Loading library…")
        }
    }
}

extension HomeView {
    struct TelevisionSeriesView: View {
        let televisionSeriesViewable: TelevisionSeriesViewable

        var body: some View {
            VStack {
                if let artwork = televisionSeriesViewable.televisionSeries?.artworkUrl {
                    TelevisionArtworkView(url: artwork).frame(height: 100)
                }
                Text(televisionSeriesViewable.seriesName).font(.title)
            }
            .padding(.vertical, 20)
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
                    .buttonStyle(.borderedProminent)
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
            HStack {
                if let artwork = televisionSeasonViewable.episodes.first?.probe.artworkUrl {
                    TelevisionArtworkView(url: artwork).frame(height: 100)
                }
                Text("Season \(televisionSeasonViewable.seasonNumber)")
            }
            .padding(.vertical, 20)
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
            VStack(alignment: .leading) {
                HStack {
                    if let artwork = televisionEpisode.probe.artworkUrl {
                        TelevisionArtworkView(url: artwork).frame(width: 100)
                    }
                    Text("\(televisionEpisode.titleShort)  \(televisionEpisode.title ?? "")")
                        .bold()
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Text(televisionEpisode.summaryWithoutMarkup ?? "")
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                if televisionEpisode.probe.status == .unsupported {
                    Text("This file can't be played.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 10)
        }
    }

    struct VideoPlayerView: View {
        @ObservedObject var appManager: AppManager
        @ObservedObject var flicManager: FlicManager
        @State private var editingFrame: TranscriptFrame?

        var body: some View {
            TelevisionNavigationView(
                cloud: appManager.cloud,
                showCloudNotices: appManager.isPlaybackPresented && appManager.featurePrompt == nil && editingFrame == nil
            ) {
                content
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if let frame = appManager.transcriptFrame {
                            ToolbarItem(placement: .topBarLeading) {
                                CaptionFrameButton(frame: frame, playback: appManager.playback) {
                                    appManager.onUserInteraction(context: .playingVideo)
                                    editingFrame = frame
                                }
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: appManager.stopPlayback)
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        if flicManager.isSimulated {
                            VStack(spacing: 6) {
                                Button("Mock Flic: simulate single click", action: flicManager.simulateClick)
                                    .buttonStyle(.bordered)
                                    .disabled(!flicManager.flicButtonState.isReady || appManager.playHistory.isEmpty)
                                if !flicManager.flicButtonState.isReady {
                                    Text("Connect the mock button in Settings before playback.")
                                } else if appManager.playHistory.isEmpty {
                                    Text("Replay becomes available after something finishes playing.")
                                } else {
                                    Text("The mock button sends the existing single-click replay request.")
                                }
                            }
                            .font(.footnote)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(.ultraThinMaterial)
                        }
                    }
            }
            .sheet(item: $editingFrame) { frame in
                TranscriptCaptionEditor(frame: frame)
            }
            .onChange(of: appManager.transcriptFrame?.id) { _, _ in editingFrame = nil }
            .modifier(FeaturePromptPresenter(
                appManager: appManager, simulation: flicManager.simulation, inPlayer: true,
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
                Text(error.localizedDescription).padding()
            case .finished:
                Button(action: appManager.onReplayRequest) {
                    Label("Replay", systemImage: "moon.zzz")
                        .font(.title)
                }
            }
        }
    }
}
