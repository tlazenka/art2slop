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
        uiView.setPlayer(player)
    }

    static func dismantleUIView(_ uiView: VideoPlayerUIView, coordinator: ()) {
        uiView.detach()
    }
}

@MainActor
struct VideoPlayerControlsView: View {
    @ObservedObject var model: PlaybackModel
    let onUserInteraction: () -> Void

    var body: some View {
        VStack {
            HStack {
                Image(systemName: "speaker.zzz").padding(.trailing, 10)
                PlaybackVolumeSlider(settings: model.volumeSettings)
            }.padding(10)
            if let audioError = model.audioError {
                Text(audioError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            }
            if let seekError = model.seekError {
                VStack(spacing: 8) {
                    Text(seekError).font(.caption)
                    Button("Retry Playback") {
                        model.retryPlayback()
                        onUserInteraction()
                    }
                }
                .padding(.horizontal, 10)
            }
            HStack {
                Button {
                    model.togglePlayback()
                    onUserInteraction()
                } label: {
                    Image(systemName: model.isPaused ? "play" : "pause")
                        .padding(.trailing, 10)
                }
                .frame(minWidth: 44, idealWidth: 44, maxWidth: 44)
                .accessibilityLabel(Text(model.isPaused ? "Play" : "Pause"))
                .disabled(model.isPreparing || model.mediaError != nil)
                Text("\((model.positionFraction * model.duration).asHMS)")
                Slider(value: $model.positionFraction, in: 0...1) { editing in
                    if editing {
                        model.beginSeeking()
                        onUserInteraction()
                    } else {
                        model.endSeeking()
                    }
                }
                .disabled(model.duration <= 0 || model.isPreparing || model.mediaError != nil)
                .accessibilityLabel("Playback position")
                Text("\(model.duration.asHMS)")
            }.padding(10)
        }
    }
}

@MainActor
struct VideoPlayerContainerView: View {
    @ObservedObject var model: PlaybackModel
    let onUserInteraction: () -> Void

    var body: some View {
        VStack {
            ZStack {
                VideoPlayerView(player: model.player)
                if let media = model.media, media.isAudio {
                    // Audio has no picture; show what is playing instead of black.
                    VStack(spacing: 12) {
                        Image(systemName: "waveform")
                            .font(.system(size: 56))
                        Text(media.title)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundColor(.secondary)
                    .padding()
                    .accessibilityElement(children: .combine)
                }
                if model.isPreparing {
                    ProgressView(model.media?.isAudio == true ? "Preparing audio…" : "Preparing video…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else if let mediaError = model.mediaError {
                    VStack(spacing: 16) {
                        Text(mediaError).multilineTextAlignment(.center)
                        Button("Retry Playback") {
                            model.retryPlayback()
                            onUserInteraction()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                }
            }
            VideoPlayerControlsView(model: model, onUserInteraction: onUserInteraction)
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
