import AVFoundation
import SwiftUI

/// Compatibility renderer for the older view name. The playback owner supplies
/// the player; constructing a view never allocates or starts another transport.
@MainActor
struct PlayerView: View {
    let player: AVPlayer

    var body: some View {
        VideoPlayerView(player: player)
    }
}
