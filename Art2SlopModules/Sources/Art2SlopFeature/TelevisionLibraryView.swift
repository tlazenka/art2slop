import SwiftUI
import Art2SlopScreens

/// The library's browsing rows, shown by TelevisionSearchView when no search
/// is active.
@MainActor
struct TelevisionLibraryContent: View {
    @ObservedObject var appManager: AppManager
    let series: [TelevisionSeries]
    let episodes: [TelevisionEpisode]
    /// The home screen's Up Next, first when there is any.
    var suggestions: [TelevisionWatchSuggestion] = []

    var body: some View {
        TelevisionWatchSuggestionsSection(appManager: appManager, suggestions: suggestions)
        if appManager.cloud.isConnected, !appManager.cloud.recommendations.isEmpty {
            Section {
                ForEach(appManager.cloud.recommendations, id: \.seriesName) { suggestion in
                    HStack {
                        Text(suggestion.seriesName)
                        Spacer()
                        FollowShowButton(appManager: appManager, seriesName: suggestion.seriesName)
                            .buttonStyle(.bordered)
                    }
                }
            } header: {
                Text("Recommended shows")
            } footer: {
                Text("The server recommends shows based on follows, viewing time and episode completion rates from viewers with similar interests.")
            }
        }
        if let wrapped = appManager.wrapped {
            NavigationLink {
                TelevisionWrappedView(store: wrapped)
                    .modifier(CloudToolbar(cloud: appManager.cloud))
            } label: {
                Label("Your Wrapped", systemImage: "sparkles")
            }
            .accessibilityIdentifier("tv.library.wrapped")
        }
        if !episodes.isEmpty {
            NavigationLink {
                TelevisionLibraryBrowser(appManager: appManager, episodes: episodes)
                    .environment(\.xuiToolbarItem, AnyView(CloudButton(cloud: appManager.cloud)))
            } label: {
                Label("Browse Series", systemImage: "rectangle.stack")
            }
            .accessibilityIdentifier("tv.library.browse")
        }
        ForEach(groupedSeries) { value in
            NavigationLink {
                HomeView.TelevisionSeasonsView(appManager: appManager, televisionSeriesViewable: value)
            } label: {
                HomeView.TelevisionSeriesView(televisionSeriesViewable: value)
            }
            .contextMenu {
                FollowShowButton(appManager: appManager, seriesName: value.seriesName)
            }
        }
        if !appManager.mediaFiles.isEmpty {
            Section("Videos & Audio") {
                ForEach(appManager.mediaFiles) { file in
                    Button {
                        appManager.startPlayback(file)
                    } label: {
                        TelevisionMediaFileRow(file: file)
                    }
                    .accessibilityIdentifier("tv.library.media.\(file.filename)")
                }
            }
        }
    }

    private var groupedSeries: [HomeView.TelevisionSeriesViewable] {
        Dictionary(grouping: episodes, by: \.seriesName).map { name, values in
            HomeView.TelevisionSeriesViewable(seriesName: name, episodes: values,
                                             televisionSeries: series.first { $0.seriesName == name })
        }.sorted { $0.seriesName < $1.seriesName }
    }
}

/// A plain video or audio file: an icon for its kind, its title, and where it resumes.
@MainActor
struct TelevisionMediaFileRow: View {
    let file: TelevisionMediaFile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: file.isAudio ? "waveform" : "film")
                .frame(width: 28)
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title)
                    .bold()
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private var detail: String {
        var parts = [file.isAudio ? "Audio" : "Video"]
        if file.probe.status == .unsupported {
            parts.append("Can't be played")
        } else if let duration = file.probe.duration {
            parts.append(duration.asHMS)
        }
        if let position = file.timeWatched, position > 0 { parts.append("Resumes at \(position.asHMS)") }
        return parts.joined(separator: " · ")
    }
}
