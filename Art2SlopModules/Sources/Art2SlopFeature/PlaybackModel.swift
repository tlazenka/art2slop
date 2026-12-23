import AVFoundation
import Combine
import ConcurrencySupport
import Foundation
import os

/// One instance is retained by AppManager for the scene's entire lifetime.
/// Views display this player's layer and issue commands to this same owner.
@MainActor
final class PlaybackModel: ObservableObject {
    enum MediaState: Equatable {
        case idle
        case preparing
        case ready
        case failed(String)
    }

    let volumeSettings: PlaybackVolumeSettings
    private let transport: any PlaybackPlayer
    private let progressStore: any PlaybackProgressStore
    private let audioSession: any PlaybackAudioSession
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Playback")
    private var volumeObservation: Task<Void, Never>?
    private var mediaServicesResetObservation: Task<Void, Never>?
    private var suspensionObservation: Task<Void, Never>?
    private var transportObservations: [Task<Void, Never>] = []
    private var itemObservations: [Task<Void, Never>] = []
    private var endObservation: Task<Void, Never>?
    private var positionTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private let eventSubject = PassthroughSubject<PlaybackEvent, Never>()
    private var endObservationEpoch = UUID()
    private var generation = UUID()
    private var playerGeneration = UUID()
    private var needsPlayerRebuild = false
    private var itemIsReady = false
    private var positionRequest: UUID?
    private var isDraggingPosition = false
    private var scrubTarget: CMTime?
    private var isRestoringPosition = false
    private var didLoadSavedPosition = false
    private var savedPositionToRestore: Double?
    private var hasResolvedPosition = false
    private var lastKnownPosition: Double?
    private var recoveryPosition: Double?
    private var intendsToPlay = false
    private var needsAudioSessionActivation = true
    private var didFinishEpisode = false
    // Measured playing time for Wrapped's time watched. A monotonic clock runs
    // while the transport reports .playing. The time goes out in .played
    // events when playing stops, when the item changes, and every five
    // minutes of continuous play, so little is lost if the app is ended.
    private let playTimeClock: @MainActor () -> ContinuousClock.Instant
    private var playingSince: ContinuousClock.Instant?
    private var unreportedPlayTime: Duration = .zero
    private var playTimeMedia: PlaybackMedia?
    static let playTimeReportInterval: Duration = .seconds(300)
    /// The slider and spoken line share a clock. Persistence keeps its own slower interval.
    static let displayInterval: TimeInterval = 0.1

    @Published private(set) var media: PlaybackMedia?
    @Published private(set) var player: AVPlayer
    @Published private(set) var mediaState: MediaState = .idle
    /// During a drag this is the requested time. Otherwise it follows the
    /// player, including while the duration needed by the slider is unknown.
    @Published private(set) var displaySeconds: TimeInterval = 0
    var positionFraction: Double {
        get { duration > 0 ? min(displaySeconds / duration, 1) : 0 }
        set { displaySeconds = min(max(newValue, 0), 1) * duration }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var timeControlStatus: AVPlayer.TimeControlStatus
    @Published private(set) var isSeeking = false
    @Published private(set) var audioError: String?
    @Published private(set) var seekError: String?

    enum PlaybackEvent {
        case ended(PlaybackMedia, session: UUID)
        case recoveryRequired(PlaybackMedia, session: UUID)
        /// One press of the Play/Pause control, independent of transport changes.
        case playPause
        /// Seconds this item actually played since its last report, at least one.
        case played(PlaybackMedia, seconds: Double)
    }

    /// The current item when it is an episode; plain files have no episode.
    var episode: TelevisionEpisode? { media?.episode }
    var sessionID: UUID { generation }
    func events() -> AsyncStream<PlaybackEvent> { eventSubject.bufferedValues() }

    /// Captures the current persistence barrier. Jobs are deliberately not
    /// canceled by presentation changes; a completed episode must stay reset.
    func flushProgressWrites() async { await progressTask?.value }
    var isPaused: Bool { timeControlStatus == .paused }
    var isPreparing: Bool { mediaState == .preparing }
    var mediaError: String? {
        if case let .failed(message) = mediaState { return message }
        return nil
    }

    init(
        volumeSettings: PlaybackVolumeSettings,
        transport: any PlaybackPlayer,
        progressStore: any PlaybackProgressStore,
        audioSession: (any PlaybackAudioSession)? = nil,
        playTimeClock: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.playTimeClock = playTimeClock
        self.volumeSettings = volumeSettings
        self.transport = transport
        self.player = transport.player
        self.progressStore = progressStore
        self.audioSession = audioSession ?? SystemPlaybackAudioSession()
        timeControlStatus = transport.timeControlStatus
        transport.volume = Float(volumeSettings.volume)
        volumeObservation = consume(volumeSettings.$volume.bufferedValues(bufferingPolicy: .bufferingNewest(1))) { [weak transport] volume in
            transport?.volume = Float(volume)
        }
        observeTransport()
        // Session notifications survive native player recreation. Register
        // once for this owner's lifetime rather than once per player/item.
        mediaServicesResetObservation = consume(transport.mediaServicesResetEvents()) { [weak self] _ in
            self?.recoverFromMediaServicesReset()
        }
        suspensionObservation = consume(transport.suspensionEvents()) { [weak self] _ in
            self?.suspendPlaybackIntent()
        }
    }

    func load(_ episode: TelevisionEpisode, resumeFromSavedPosition: Bool = true) {
        load(PlaybackMedia.episode(episode), resumeFromSavedPosition: resumeFromSavedPosition)
    }

    func load(_ media: PlaybackMedia, resumeFromSavedPosition: Bool = true) {
        prepare(media, resumeFromSavedPosition: resumeFromSavedPosition, positionOverride: nil)
    }

    /// Loads `media` to play from `seconds` in, such as a line found in its
    /// transcript, instead of from where it was left. Zero or less starts it
    /// from the beginning.
    func load(_ media: PlaybackMedia, startingAt seconds: TimeInterval) {
        let start = seconds.isFinite ? max(0, seconds) : 0
        prepare(media, resumeFromSavedPosition: false, positionOverride: start)
    }

    private func prepare(
        _ media: PlaybackMedia,
        resumeFromSavedPosition: Bool,
        positionOverride: Double?
    ) {
        closePlayTime()
        generation = UUID()
        let itemRequest = generation
        intendsToPlay = false
        cancelPositionRequest()
        transport.pause()
        checkpointPosition()
        itemIsReady = false
        clearItemObservations()
        let restoreRequest = beginPositionRequest(seeking: false, restoring: true)
        hasResolvedPosition = false
        lastKnownPosition = nil
        recoveryPosition = positionOverride
        intendsToPlay = true
        self.media = media
        mediaState = .preparing
        audioError = nil
        seekError = nil
        didFinishEpisode = false
        displaySeconds = 0
        duration = 0

        rebuildPlayerIfNeeded()
        guard generation == itemRequest else { return }

        let item = AVPlayerItem(url: media.localUrl)
        transport.volume = Float(volumeSettings.volume)
        // Observe preparation before association starts loading the media.
        observe(item: item, media: media, request: itemRequest)
        guard generation == itemRequest else { return }
        transport.replaceCurrentItem(with: item)
        receiveTimeControlStatus(transport.timeControlStatus)
        let store = progressStore
        enqueueProgressWrite { try await store.select(media) }

        if let positionOverride {
            savedPositionToRestore = positionOverride > 0 ? positionOverride : nil
            didLoadSavedPosition = true
            completePreparationIfPossible()
            return
        }
        guard resumeFromSavedPosition else {
            didLoadSavedPosition = true
            completePreparationIfPossible()
            return
        }
        let priorWrites = progressTask
        positionTask = Task { [weak self, store] in
            await priorWrites?.value
            guard !Task.isCancelled else { return }
            let seconds: Double?
            do {
                seconds = try await store.loadPosition(for: media)
            } catch {
                guard !Task.isCancelled else { return }
                print("Error restoring playback position: \(error.localizedDescription)")
                seconds = nil
            }
            guard !Task.isCancelled, let self, self.positionRequest == restoreRequest else { return }
            self.positionTask = nil
            self.savedPositionToRestore = seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            self.didLoadSavedPosition = true
            self.completePreparationIfPossible()
        }
    }

    func play() {
        guard media != nil else { return }
        if mediaError != nil {
            retryPlayback()
            return
        }
        seekError = nil
        cancelPositionRequest()
        intendsToPlay = true
        if itemIsReady { mediaState = .ready }
        resumeTransport()
    }

    func retryPlayback() {
        guard let media, mediaError != nil || seekError != nil else { return }
        prepare(media, resumeFromSavedPosition: true, positionOverride: recoveryPosition)
    }

    func pauseForCaption(of video: PlaybackMedia) -> TranscriptFrame? {
        guard let media, media.id == video.id, media.supportsCaptions, mediaState == .ready,
              !isSeeking, !isRestoringPosition, !didFinishEpisode else { return nil }
        // Pause before sampling. The last slider tick can lag behind the visible frame.
        pause()
        return media.captionFrame(at: transport.currentTime.seconds, duration: duration)
    }

    func pause() {
        intendsToPlay = false
        cancelPositionRequest()
        transport.pause()
        checkpointPosition()
        if itemIsReady, mediaError == nil { mediaState = .ready }
        needsAudioSessionActivation = true
        do {
            try audioSession.deactivate()
        } catch {
            reportAudioError(error, operation: "deactivation", message: "Playback is paused, but the system reported an audio-session error.")
        }
        receiveTimeControlStatus(transport.timeControlStatus)
    }

    func togglePlayback() {
        if mediaState == .ready { eventSubject.send(.playPause) }
        if isPaused { play() } else { pause() }
    }

    func beginSeeking() {
        guard media != nil, itemIsReady, mediaError == nil else { return }
        seekError = nil
        if hasResolvedPosition, !isSeeking, !isRestoringPosition {
            _ = recordPosition(transport.currentTime.seconds, updateDisplay: false)
        }
        let status = transport.timeControlStatus
        receiveTimeControlStatus(status)
        if positionRequest == nil {
            // Native playback can resume independently after an interruption.
            // Capture that actual state for a new scrub; overlapping seeks and
            // restoration instead retain their already-recorded play intent.
            intendsToPlay = status != .paused
        }
        _ = beginPositionRequest(seeking: true, restoring: false)
        isDraggingPosition = true
        mediaState = .ready
        // This is a temporary transport pause. Keep both playback intent and
        // the audio session active until the seek finishes or a command cancels it.
        transport.pause()
        receiveTimeControlStatus(transport.timeControlStatus)
    }

    func updateSeeking(to fraction: Double) {
        guard isDraggingPosition, let request = positionRequest, fraction.isFinite, duration > 0 else { return }
        positionFraction = fraction
        guard media?.isAudio == false else { return }
        // Preview the last frame without visiting the end until the user releases.
        let lastFrame = max(0, duration - 1.0 / 600)
        scrub(to: min(displaySeconds, lastFrame), request: request)
    }

    func endSeeking() {
        guard isDraggingPosition, let request = positionRequest else { return }
        isDraggingPosition = false
        guard duration.isFinite, duration > 0, displaySeconds.isFinite else {
            cancelPositionRequest()
            if intendsToPlay { resumeTransport() }
            return
        }
        scrub(to: min(displaySeconds, duration), request: request)
    }

    /// The thumb follows input immediately. AVPlayer works on one seek at a
    /// time and skips intermediate targets if the user moves faster than decoding.
    private func scrub(to seconds: Double, request: UUID) {
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        if target == scrubTarget, positionTask == nil {
            // The exact preview already landed. Reuse it on release.
            if !isDraggingPosition { finishPositionRequest(request, finished: true) }
            return
        }
        scrubTarget = target
        guard positionTask == nil else { return }
        // A stop or replacement during preview must not save a transient frame.
        hasResolvedPosition = false
        positionTask = Task { [weak self, transport] in
            while !Task.isCancelled, self?.positionRequest == request, let target = self?.scrubTarget {
                if self?.isDraggingPosition == false { self?.ensureEndObservation() }
                let finished = await transport.seek(to: target, precise: true)
                guard !Task.isCancelled, let self, self.positionRequest == request else { return }
                guard self.scrubTarget == target else { continue }
                self.positionTask = nil
                if !self.isDraggingPosition {
                    self.finishPositionRequest(request, finished: finished)
                } else if !finished {
                    // A missed preview is retryable, including at the same position.
                    self.scrubTarget = nil
                }
                return
            }
        }
    }

    func stop() {
        closePlayTime()
        generation = UUID()
        pause()
        itemIsReady = false
        clearItemObservations()
        transport.replaceCurrentItem(with: nil)
        media = nil
        duration = 0
        displaySeconds = 0
        hasResolvedPosition = false
        lastKnownPosition = nil
        recoveryPosition = nil
        seekError = nil
        mediaState = .idle
        receiveTimeControlStatus(transport.timeControlStatus)
    }

    private func resumeTransport() {
        guard media != nil, itemIsReady, mediaError == nil, intendsToPlay else { return }
        transport.volume = Float(volumeSettings.volume)
        if needsAudioSessionActivation {
            do {
                try audioSession.activate()
                needsAudioSessionActivation = false
                audioError = nil
            } catch {
                // A failed session request must not look like successful play.
                // Keep activation retryable and wait for an explicit command.
                intendsToPlay = false
                transport.pause()
                receiveTimeControlStatus(transport.timeControlStatus)
                reportAudioError(error, operation: "activation", message: "Audio could not start. Tap Play to try again.")
                return
            }
        }
        // An explicit Play after canceling restoration deliberately accepts
        // the current position. Until then, a canceled lookup/seek must never
        // make an initial zero eligible for persistence.
        hasResolvedPosition = true
        _ = recordPosition(transport.currentTime.seconds)
        recoveryPosition = nil
        transport.play()
        receiveTimeControlStatus(transport.timeControlStatus)
    }

    private func reportAudioError(_ error: Error, operation: String, message: String) {
        logger.error("Audio session \(operation, privacy: .public) failed: \(String(describing: error), privacy: .private)")
        audioError = message
    }

    private func receiveTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        let wasPaused = isPaused
        timeControlStatus = status
        trackPlayTime(status)
        if status == .paused, !wasPaused, !isSeeking, !isRestoringPosition {
            // An automatic pause is user-visible state too. It must not leave
            // an old play intent that a later scrub can unexpectedly resume.
            intendsToPlay = false
        }
    }

    private func suspendPlaybackIntent() {
        intendsToPlay = false
        needsAudioSessionActivation = true
        cancelPositionRequest()
        if itemIsReady, mediaError == nil { mediaState = .ready }
        receiveTimeControlStatus(transport.timeControlStatus)
    }

    private func beginPositionRequest(seeking: Bool, restoring: Bool) -> UUID {
        let request = UUID()
        positionRequest = request
        positionTask?.cancel()
        positionTask = nil
        scrubTarget = nil
        isDraggingPosition = false
        isSeeking = seeking
        isRestoringPosition = restoring
        didLoadSavedPosition = false
        savedPositionToRestore = nil
        invalidateEndObservation()
        // Invalidate the old callback before native cancellation, which can
        // itself finish a pending seek. A queued callback is harmless as well.
        transport.cancelPendingSeeks()
        return request
    }

    private func cancelPositionRequest() {
        if positionRequest != nil { invalidateEndObservation() }
        let wasSeeking = isSeeking
        positionRequest = nil
        positionTask?.cancel()
        positionTask = nil
        scrubTarget = nil
        isDraggingPosition = false
        isSeeking = false
        isRestoringPosition = false
        didLoadSavedPosition = false
        savedPositionToRestore = nil
        transport.cancelPendingSeeks()
        if wasSeeking { realignPositionDisplay() }
        ensureEndObservation()
    }

    private func realignPositionDisplay() {
        guard itemIsReady else { return }
        let actual = transport.currentTime.seconds
        let seconds = actual.isFinite && actual >= 0 ? actual : lastKnownPosition ?? 0
        displaySeconds = duration > 0 ? min(seconds, duration) : seconds
    }

    private func finishPositionRequest(_ request: UUID, finished: Bool) {
        guard positionRequest == request else { return }
        let wasRestoring = isRestoringPosition
        positionTask = nil
        positionRequest = nil
        scrubTarget = nil
        isSeeking = false
        isRestoringPosition = false
        didLoadSavedPosition = false
        savedPositionToRestore = nil
        mediaState = itemIsReady ? .ready : .preparing
        // Keep the handler armed before this seek was submitted: a genuine end
        // from that seek may already be queued. Lookup-only or abandoned scrubs
        // need a new handler before playback can continue.
        ensureEndObservation()
        guard finished else {
            intendsToPlay = false
            if !wasRestoring { realignPositionDisplay() }
            seekError = wasRestoring
                ? "The saved playback position could not be restored. Retry playback, or tap Play to continue."
                : "The seek was interrupted. Try seeking again, or retry playback."
            receiveTimeControlStatus(transport.timeControlStatus)
            return
        }
        hasResolvedPosition = true
        _ = recordPosition(transport.currentTime.seconds)
        recoveryPosition = nil
        if !wasRestoring { checkpointPosition() }
        if intendsToPlay {
            resumeTransport()
        } else {
            receiveTimeControlStatus(transport.timeControlStatus)
        }
    }

    private func observe(item: AVPlayerItem, media: PlaybackMedia, request: UUID) {
        retainItemObservation(consume(transport.itemStatusValues(of: item)) { [weak self] _ in
            guard let self, self.generation == request, !self.didFinishEpisode else { return }
            switch self.transport.status(of: item) {
            case .unknown:
                self.itemIsReady = false
                self.mediaState = .preparing
            case .readyToPlay:
                let becameReady = !self.itemIsReady
                self.itemIsReady = true
                if becameReady { self.completePreparationIfPossible() }
            case .failed:
                self.failMedia("This \(media.noun) could not be played.", error: self.transport.error(for: item))
            @unknown default:
                self.failMedia("The \(media.noun) reported an unsupported playback state.", error: self.transport.error(for: item))
            }
        }, request: request)
        guard generation == request else { return }
        retainItemObservation(consume(transport.failuresToEnd(of: item)) { [weak self] failure in
            guard let self, self.generation == request, !self.didFinishEpisode else { return }
            self.failMedia("Playback stopped before this \(media.noun) finished.", error: failure.error)
        }, request: request)
        guard generation == request else { return }
        retainItemObservation(consume(transport.durationValues(of: item)) { [weak self] seconds in
            guard let self, self.generation == request, !self.didFinishEpisode else { return }
            let fraction = self.positionFraction
            let wasDragging = self.isDraggingPosition && self.duration > 0
            self.duration = seconds.isFinite && seconds > 0 ? seconds : 0
            if wasDragging, self.duration > 0 {
                // A refined duration changes the time under a stationary thumb.
                self.updateSeeking(to: fraction)
            } else if let position = self.lastKnownPosition, !self.isSeeking {
                _ = self.recordPosition(position)
            }
        }, request: request)
        guard generation == request else { return }
        retainItemObservation(consume(transport.timeValues(every: Self.displayInterval)) { [weak self, weak item] _ in
            guard let self, let item, self.transport.currentItem === item,
                  self.generation == request, !self.isSeeking, !self.isRestoringPosition,
                  self.itemIsReady, self.hasResolvedPosition, !self.didFinishEpisode else { return }
            _ = self.recordPosition(self.transport.currentTime.seconds)
        }, request: request)
        guard generation == request else { return }
        retainItemObservation(consume(transport.timeValues(every: 5)) { [weak self, weak item] _ in
            self?.checkpointPlayTime()
            guard let self, let item, self.transport.currentItem === item,
                  self.generation == request, !self.isSeeking, !self.isRestoringPosition,
                  self.itemIsReady, self.hasResolvedPosition, !self.didFinishEpisode else { return }
            // A queued periodic callback may carry a pre-seek time. Sampling
            // the current timeline keeps it from undoing the seek checkpoint.
            let seconds = self.transport.currentTime.seconds
            guard self.recordPosition(seconds, updateDisplay: false) else { return }
            let store = self.progressStore
            self.enqueueProgressWrite { try await store.savePosition(seconds, for: media) }
        }, request: request)
    }

    private func retainItemObservation(_ observation: Task<Void, Never>, request: UUID) {
        // Subscription is synchronous; consumption belongs to a cancellable task.
        guard generation == request else {
            observation.cancel()
            return
        }
        itemObservations.append(observation)
    }

    /// Only actual, resolved media times can become resume points. In
    /// particular, slider arithmetic and an unresolved initial zero cannot.
    private func checkpointPosition() {
        guard let media, itemIsReady, transport.currentItem != nil,
              mediaError == nil, hasResolvedPosition, !isRestoringPosition,
              !isSeeking, !didFinishEpisode else { return }
        let seconds = transport.currentTime.seconds
        guard recordPosition(seconds) else { return }
        let store = progressStore
        enqueueProgressWrite { try await store.savePosition(seconds, for: media) }
    }

    @discardableResult
    private func recordPosition(_ seconds: Double, updateDisplay: Bool = true) -> Bool {
        guard seconds.isFinite, seconds >= 0 else { return false }
        lastKnownPosition = seconds
        if updateDisplay {
            displaySeconds = duration > 0 ? min(seconds, duration) : seconds
        }
        return true
    }

    private func completePreparationIfPossible() {
        guard media != nil, itemIsReady, mediaError == nil else { return }
        guard isRestoringPosition else {
            mediaState = .ready
            if positionRequest == nil, intendsToPlay { resumeTransport() }
            return
        }
        guard didLoadSavedPosition, let request = positionRequest else { return }
        let seconds = savedPositionToRestore
        didLoadSavedPosition = false
        savedPositionToRestore = nil
        if let seconds {
            let seekRequest = beginPositionRequest(seeking: false, restoring: true)
            ensureEndObservation()
            seek(to: seconds, request: seekRequest)
        } else {
            finishPositionRequest(request, finished: true)
        }
    }

    private func observeTransport() {
        let request = playerGeneration
        transportObservations.append(consume(transport.timeControlStatusValues()) { [weak self] _ in
            guard let self, self.playerGeneration == request else { return }
            // A buffered old pause must not overwrite a newer native command.
            self.receiveTimeControlStatus(self.transport.timeControlStatus)
        })
        transportObservations.append(consume(transport.playerStatusValues()) { [weak self] _ in
            guard let self, self.playerGeneration == request, self.transport.status == .failed else { return }
            self.needsPlayerRebuild = true
            self.failMedia("The playback engine could not continue. Retry playback to restart it.", error: self.transport.playerError)
        })
    }

    private func rebuildPlayerIfNeeded(force: Bool = false) {
        guard force || needsPlayerRebuild || transport.status == .failed else { return }
        playerGeneration = UUID()
        transportObservations.forEach { $0.cancel() }
        transportObservations.removeAll()
        clearItemObservations()
        transport.rebuildPlayer()
        player = transport.player
        transport.volume = Float(volumeSettings.volume)
        needsPlayerRebuild = false
        needsAudioSessionActivation = true
        timeControlStatus = transport.timeControlStatus
        observeTransport()
    }

    private func recoverFromMediaServicesReset() {
        // The old native objects are no longer a reliable source of time.
        // Preserve our last valid sample, including across a second reset
        // while an explicit retry is still preparing. Completed episodes
        // retain their reset-to-zero semantics.
        let selectedMedia = media
        let position = didFinishEpisode ? 0 : (lastKnownPosition ?? recoveryPosition)
        generation = UUID()
        intendsToPlay = false
        itemIsReady = false
        hasResolvedPosition = false
        if let selectedMedia {
            mediaState = .failed("Media services restarted. Tap Retry Playback to resume this \(selectedMedia.noun).")
        } else {
            mediaState = .idle
        }
        seekError = nil
        audioError = nil
        cancelPositionRequest()
        clearItemObservations()
        recoveryPosition = position
        if let position {
            displaySeconds = duration > 0 ? min(position, duration) : position
        }
        needsAudioSessionActivation = true
        rebuildPlayerIfNeeded(force: true)
        do {
            // Reapply category/mode/options without activating the session.
            // Only a later explicit user command may start audio again.
            try audioSession.resetConfiguration()
        } catch {
            reportAudioError(error, operation: "reset configuration", message: "Audio could not be reconfigured. Retry Playback to try again.")
        }
        if let selectedMedia { eventSubject.send(.recoveryRequired(selectedMedia, session: generation)) }
    }

    private func failMedia(_ message: String, error: Error?) {
        guard media != nil, mediaError == nil else { return }
        let wasActive = !needsAudioSessionActivation
        generation = UUID()
        intendsToPlay = false
        itemIsReady = false
        mediaState = .failed(error.map { "\(message) \($0.localizedDescription)" } ?? message)
        cancelPositionRequest()
        clearItemObservations()
        transport.pause()
        transport.replaceCurrentItem(with: nil)
        needsAudioSessionActivation = true
        if wasActive {
            do { try audioSession.deactivate() }
            catch { reportAudioError(error, operation: "deactivation", message: "The system reported an audio-session error after playback failed.") }
        }
        if let error { logger.error("Media playback failed: \(String(describing: error), privacy: .private)") }
        receiveTimeControlStatus(transport.timeControlStatus)
        if let media { eventSubject.send(.recoveryRequired(media, session: generation)) }
    }

    private func ensureEndObservation() {
        guard itemIsReady, mediaError == nil, endObservation == nil, let item = transport.currentItem,
              let media = self.media, !didFinishEpisode else { return }
        let itemRequest = generation
        let epoch = UUID()
        endObservationEpoch = epoch
        endObservation = consume(transport.endEvents(of: item)) { [weak self, weak item] _ in
            guard let self, let item, self.generation == itemRequest,
                  self.endObservationEpoch == epoch,
                  self.transport.currentItem === item, !self.didFinishEpisode else { return }
            self.didFinishEpisode = true
            self.pause()
            self.clearItemObservations()
            let store = self.progressStore
            self.enqueueProgressWrite { try await store.resetPosition(for: media) }
            self.closePlayTime()
            self.eventSubject.send(.ended(media, session: self.generation))
        }
    }

    private func invalidateEndObservation() {
        // Removing the native observer alone cannot reject delivery that was
        // already queued for the same item before a new position operation.
        endObservationEpoch = UUID()
        endObservation?.cancel()
        endObservation = nil
    }

    private func clearItemObservations() {
        invalidateEndObservation()
        itemObservations.forEach { $0.cancel() }
        itemObservations.removeAll()
    }

    private func seek(to seconds: Double, request: UUID) {
        let transport = transport
        positionTask = Task { [weak self, transport] in
            guard !Task.isCancelled else { return }
            let finished = await transport.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), precise: false)
            guard !Task.isCancelled else { return }
            self?.finishPositionRequest(request, finished: finished)
        }
    }

    private func trackPlayTime(_ status: AVPlayer.TimeControlStatus) {
        if status == .playing {
            guard playingSince == nil, let media else { return }
            if playTimeMedia?.id != media.id {
                reportPlayTime()
                unreportedPlayTime = .zero
                playTimeMedia = media
            }
            playingSince = playTimeClock()
        } else {
            accumulatePlayTime(continuing: false)
            reportPlayTime()
        }
    }

    /// Adds the time since playing began; `continuing` keeps the clock running.
    private func accumulatePlayTime(continuing: Bool) {
        guard let since = playingSince else { return }
        let now = playTimeClock()
        unreportedPlayTime += since.duration(to: now)
        playingSince = continuing ? now : nil
    }

    private func reportPlayTime() {
        guard let media = playTimeMedia else { return }
        let parts = unreportedPlayTime.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        guard seconds >= 1 else { return }
        unreportedPlayTime = .zero
        eventSubject.send(.played(media, seconds: seconds))
    }

    private func checkpointPlayTime() {
        guard playingSince != nil else { return }
        accumulatePlayTime(continuing: true)
        if unreportedPlayTime >= Self.playTimeReportInterval { reportPlayTime() }
    }

    /// The item is ending, changing or stopping: report its time and start over.
    private func closePlayTime() {
        accumulatePlayTime(continuing: false)
        reportPlayTime()
        unreportedPlayTime = .zero
        playTimeMedia = nil
    }

    private func enqueueProgressWrite(_ operation: @escaping @MainActor () async throws -> Void) {
        let previous = progressTask
        let logger = logger
        progressTask = Task {
            await previous?.value
            do { try await operation() }
            catch { logger.error("Playback persistence failed: \(String(describing: error), privacy: .private)") }
        }
    }

    private func consume<Value>(
        _ values: AsyncStream<Value>,
        receive: @escaping @MainActor (Value) -> Void
    ) -> Task<Void, Never> {
        Task {
            for await value in values {
                guard !Task.isCancelled else { return }
                receive(value)
            }
        }
    }

    deinit {
        volumeObservation?.cancel()
        mediaServicesResetObservation?.cancel()
        suspensionObservation?.cancel()
        transportObservations.forEach { $0.cancel() }
        itemObservations.forEach { $0.cancel() }
        endObservation?.cancel()
        positionTask?.cancel()
        eventSubject.send(completion: .finished)
    }

}
