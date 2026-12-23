//
//  ContentView.swift
//  AVPlayer-SwiftUI
//
//  Created by Chris Mash on 11/09/2019.
//  Copyright © 2019 Chris Mash. All rights reserved.
//

import SwiftUI
import AVFoundation
import Combine
import ConcurrencySupport

/// Rendering only. Playback lifetime belongs to AppManager's PlaybackModel.
@MainActor
final class VideoPlayerUIView: UIView {
    private let playerLayer = AVPlayerLayer()
    private(set) var player: AVPlayer?
    private var isApplicationActive: Bool
    private var lifecycleTask: Task<Void, Never>?

    var displayedPlayer: AVPlayer? { playerLayer.player }

    convenience init(player: AVPlayer) {
        let center = NotificationCenter.default
        let activity = center.publisher(for: UIApplication.willResignActiveNotification)
            .map { _ in false }
            .merge(with: center.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in true })
            .bufferedValues()
        self.init(
            player: player,
            isApplicationActive: UIApplication.shared.applicationState == .active,
            activity: activity
        )
    }

    /// The renderer can be exercised without an application or connected scene.
    /// Production supplies the system lifecycle above; tests supply their own
    /// initial state and, when needed, a private stream of activity changes.
    init(player: AVPlayer, isApplicationActive: Bool, activity: AsyncStream<Bool>? = nil) {
        self.isApplicationActive = isApplicationActive
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(playerLayer)
        setPlayer(player)
        guard let activity else { return }
        lifecycleTask = Task { [weak self] in
            for await isActive in activity {
                guard !Task.isCancelled, let self else { return }
                self.isApplicationActive = isActive
                self.playerLayer.player = isActive ? self.player : nil
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setPlayer(_ player: AVPlayer?) {
        self.player = player
        playerLayer.player = isApplicationActive ? player : nil
    }

    deinit { lifecycleTask?.cancel() }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    func detach() {
        setPlayer(nil)
        lifecycleTask?.cancel()
        lifecycleTask = nil
    }
}

@MainActor
struct VideoPlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> VideoPlayerUIView {
        VideoPlayerUIView(player: player)
    }

    func updateUIView(_ uiView: VideoPlayerUIView, context: Context) {
        if uiView.player !== player { uiView.setPlayer(player) }
    }

    static func dismantleUIView(_ uiView: VideoPlayerUIView, coordinator: ()) {
        uiView.detach()
    }
}

@MainActor
struct VideoPlayerControlsView: View {
    @ObservedObject var model: PlaybackModel
    let onUserInteraction: () -> Void
    @State private var editingPosition = false
    @State private var transcript: PlaybackTranscript?

    private var position: Binding<Double> {
        Binding(get: { model.positionFraction }, set: { fraction in
            // Keyboard and accessibility adjustments can arrive without a drag.
            if !editingPosition {
                model.beginSeeking()
                onUserInteraction()
            }
            model.updateSeeking(to: fraction)
            if !editingPosition { model.endSeeking() }
        })
    }

    var body: some View {
        let seconds = model.displaySeconds
        let elapsed = seconds.asHMS
        VStack {
            if let line = transcript?.line(at: seconds) {
                Text(verbatim: line)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("tv.player.transcript")
            }
            if let audioError = model.audioError {
                Label(audioError, systemImage: "speaker.slash")
                    .font(.footnote)
            }
            if let seekError = model.seekError {
                Label(seekError, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                Button("Retry Playback") {
                    model.retryPlayback()
                    onUserInteraction()
                }
            }
            HStack {
                // Only an explicit press records a play/pause event.
                Button(model.isPaused ? "Play" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill") {
                    model.togglePlayback()
                    onUserInteraction()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .labelStyle(.iconOnly)
                Slider(value: position, in: 0...1) {
                    Text("Playback position")
                } minimumValueLabel: {
                    Text(elapsed).monospacedDigit()
                } maximumValueLabel: {
                    Text(model.duration.asHMS).monospacedDigit()
                } onEditingChanged: { editing in
                    editingPosition = editing
                    if editing {
                        model.beginSeeking()
                        onUserInteraction()
                    } else {
                        model.endSeeking()
                    }
                }
                .disabled(model.duration <= 0)
                .accessibilityValue("\(elapsed) of \(model.duration.asHMS)")
            }
            PlaybackVolumeSlider(settings: model.volumeSettings)
        }
        .padding(.horizontal)
        .task {
            guard let path = model.media?.localUrl.lastPathComponent,
                  let queue = await TelevisionContentService.shared.queue() else { return }
            for await active in await queue.transcriptionActivity(for: path) {
                guard !Task.isCancelled else { return }
                if active {
                    transcript = nil
                    continue
                }
                let loaded = try? await queue.content.store.playbackTranscript(at: path)
                guard !Task.isCancelled else { return }
                transcript = loaded
            }
        }
    }
}

@MainActor
struct VideoPlayerContainerView: View {
    @ObservedObject var model: PlaybackModel
    let onUserInteraction: () -> Void

    var body: some View {
        if model.isPreparing {
            ProgressView(model.media?.isAudio == true ? "Preparing audio…" : "Preparing video…")
        } else if let mediaError = model.mediaError {
            ContentUnavailableView {
                Label("Playback unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(mediaError)
            } actions: {
                Button("Retry Playback") {
                    model.retryPlayback()
                    onUserInteraction()
                }
            }
        } else {
            VStack {
                if let media = model.media, media.isAudio {
                    Label(media.title, systemImage: "waveform")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VideoPlayerView(player: model.player)
                }
                VideoPlayerControlsView(model: model, onUserInteraction: onUserInteraction)
                    .id(model.sessionID)
            }
        }
    }
}

@MainActor
struct VideoView: View {
    @ObservedObject var appManager: AppManager

    var body: some View {
        VideoPlayerContainerView(model: appManager.playback) {
            appManager.onUserInteraction(context: .playingVideo)
        }
    }
}
