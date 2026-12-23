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
            label: { Text("Playback volume") },
            minimumValueLabel: { Image(systemName: "speaker.fill") },
            maximumValueLabel: { Image(systemName: "speaker.wave.3.fill") },
            onEditingChanged: onEditingChanged
        )
        .labelsHidden()
        .accessibilityLabel("Playback volume")
    }
}
