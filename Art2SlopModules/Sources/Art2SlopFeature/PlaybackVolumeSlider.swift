import SwiftUI

@MainActor
struct PlaybackVolumeSlider: View {
    @ObservedObject var settings: PlaybackVolumeSettings
    private let onEditingChanged: (Bool) -> Void

    init(
        settings: PlaybackVolumeSettings,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.settings = settings
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        Slider(
            value: Binding(
                get: { settings.volume },
                set: { settings.setVolume($0) }
            ),
            in: 0...1,
            onEditingChanged: onEditingChanged
        )
        .accessibilityLabel("Playback volume")
    }
}
