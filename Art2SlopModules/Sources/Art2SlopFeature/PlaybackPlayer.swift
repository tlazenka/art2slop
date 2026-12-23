import AVFoundation
import Combine
import ConcurrencySupport
import Foundation

struct PlaybackFailure {
    let error: Error?
}

/// Commands and streams belong to the retained playback owner. A stream
/// subscribes before returning; cancellation releases its native observation.
@MainActor
protocol PlaybackPlayer: AnyObject {
    var player: AVPlayer { get }
    var volume: Float { get set }
    var currentItem: AVPlayerItem? { get }
    var currentTime: CMTime { get }
    var status: AVPlayer.Status { get }
    var playerError: Error? { get }
    var timeControlStatus: AVPlayer.TimeControlStatus { get }
    func status(of item: AVPlayerItem) -> AVPlayerItem.Status
    func error(for item: AVPlayerItem) -> Error?
    func rebuildPlayer()
    func replaceCurrentItem(with item: AVPlayerItem?)
    func play()
    func pause()
    func cancelPendingSeeks()
    func seek(to time: CMTime, precise: Bool) async -> Bool
    func durationValues(of item: AVPlayerItem) -> AsyncStream<Double>
    func timeValues(every interval: Double) -> AsyncStream<Double>
    func endEvents(of item: AVPlayerItem) -> AsyncStream<Void>
    func failuresToEnd(of item: AVPlayerItem) -> AsyncStream<PlaybackFailure>
    func playerStatusValues() -> AsyncStream<AVPlayer.Status>
    func itemStatusValues(of item: AVPlayerItem) -> AsyncStream<AVPlayerItem.Status>
    func timeControlStatusValues() -> AsyncStream<AVPlayer.TimeControlStatus>
    func suspensionEvents() -> AsyncStream<Void>
    func mediaServicesResetEvents() -> AsyncStream<Void>
}

@MainActor
final class AVPlaybackPlayer: PlaybackPlayer {
    private(set) var player: AVPlayer

    init(player: AVPlayer? = nil) { self.player = player ?? AVPlayer() }

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }
    var currentItem: AVPlayerItem? { player.currentItem }
    var currentTime: CMTime { player.currentTime() }
    var status: AVPlayer.Status { player.status }
    var playerError: Error? { player.error }
    var timeControlStatus: AVPlayer.TimeControlStatus { player.timeControlStatus }
    func status(of item: AVPlayerItem) -> AVPlayerItem.Status { item.status }
    func error(for item: AVPlayerItem) -> Error? { item.error }

    func rebuildPlayer() {
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        player = AVPlayer()
    }

    func replaceCurrentItem(with item: AVPlayerItem?) { player.replaceCurrentItem(with: item) }
    func play() { player.play() }
    func pause() { player.pause() }
    func cancelPendingSeeks() { player.currentItem?.cancelPendingSeeks() }

    func seek(to time: CMTime, precise: Bool) async -> Bool {
        guard !Task.isCancelled else { return false }
        // The owner cancels native seeks before replacing a position request.
        // Capture this player so an obsolete await cannot switch to a rebuilt one.
        let observedPlayer = player
        let finished: Bool
        if precise {
            finished = await observedPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            finished = await observedPlayer.seek(to: time)
        }
        return finished && !Task.isCancelled
    }

    func durationValues(of item: AVPlayerItem) -> AsyncStream<Double> {
        item.publisher(for: \.duration, options: [.initial, .new])
            .map(\.seconds)
            .bufferedValues(bufferingPolicy: .bufferingNewest(1))
    }

    func timeValues(every interval: Double) -> AsyncStream<Double> {
        let observedPlayer = player
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let token = observedPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: interval, preferredTimescale: 600), queue: .main
            ) { time in continuation.yield(time.seconds) }
            continuation.onTermination = { _ in
                // Removal stays bound to the native player that created the token.
                observedPlayer.removeTimeObserver(token)
            }
        }
    }

    func timeControlStatusValues() -> AsyncStream<AVPlayer.TimeControlStatus> {
        player.publisher(for: \.timeControlStatus, options: [.initial, .new])
            .bufferedValues(bufferingPolicy: .bufferingNewest(1))
    }

    func playerStatusValues() -> AsyncStream<AVPlayer.Status> {
        player.publisher(for: \.status, options: [.initial, .new])
            .bufferedValues(bufferingPolicy: .bufferingNewest(1))
    }

    func itemStatusValues(of item: AVPlayerItem) -> AsyncStream<AVPlayerItem.Status> {
        item.publisher(for: \.status, options: [.initial, .new])
            .bufferedValues(bufferingPolicy: .bufferingNewest(1))
    }

    func suspensionEvents() -> AsyncStream<Void> {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        let interruptions = center.publisher(for: AVAudioSession.interruptionNotification, object: session)
            .filter { notification in
                guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return false }
                return AVAudioSession.InterruptionType(rawValue: value) == .began
            }.map { _ in () }
        let routeChanges = center.publisher(for: AVAudioSession.routeChangeNotification, object: session)
            .filter { notification in
                guard let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return false }
                return AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable
            }.map { _ in () }
        return Publishers.Merge(interruptions, routeChanges).bufferedValues()
    }

    func mediaServicesResetEvents() -> AsyncStream<Void> {
        NotificationCenter.default.publisher(
            for: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance()
        ).map { _ in () }.bufferedValues()
    }

    func endEvents(of item: AVPlayerItem) -> AsyncStream<Void> {
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .map { _ in () }.bufferedValues()
    }

    func failuresToEnd(of item: AVPlayerItem) -> AsyncStream<PlaybackFailure> {
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .map { PlaybackFailure(error: $0.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error) }
            .bufferedValues()
    }
}
