import SwiftUI
import Art2SlopModel
import Art2SlopScreens

/// The user's series through the screens generated from Art2SlopDefinitions'
/// x-ui: `LibraryScreen` shows them as a horizontal pager, each opening its
/// episodes in `EpisodesScreen`. Choosing an episode plays it.
@MainActor
struct TelevisionLibraryBrowser: View {
    @ObservedObject var appManager: AppManager
    /// The episodes the last scan found. All but those AVFoundation could not
    /// open are shown.
    let episodes: [TelevisionEpisode]
    @State private var series: [Series] = []
    @State private var loaded = false

    var body: some View {
        LibraryScreen(items: series)
            .environment(\.xuiSelect, XUISelectAction { item in
                guard let value = item as? Episode,
                      let episode = episodes.first(where: { $0.localUrl == value.localUrl }) else { return }
                appManager.startPlayback(episode)
            })
            .overlay {
                if loaded && series.isEmpty {
                    ContentUnavailableView(
                        "No Series",
                        systemImage: "tv",
                        description: Text("Name episodes like Example Show - S01E02.mp4 to group them by series.")
                    )
                }
            }
            // Probes and imports publish a new listing; load the screens' copy again.
            .task(id: Load(revision: appManager.listingRevision, episodes: episodes.map(\.localUrl))) {
                let playable = Set(episodes.filter { $0.probe.status != .unsupported }.map(\.localUrl))
                series = (try? await appManager.dataManager.getLibraryValues(playable: playable)) ?? []
                loaded = true
            }
    }

    private struct Load: Hashable {
        let revision: Int
        let episodes: [URL]
    }
}
