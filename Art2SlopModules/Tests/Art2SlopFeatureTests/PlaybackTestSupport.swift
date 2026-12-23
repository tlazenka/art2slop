import AVFoundation
import Foundation
import SwiftData
@testable import Art2SlopFeature

final class TestPlaybackObservationState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancellations = 0

    var cancellationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellations
    }

    var isCancelled: Bool { cancellationCount > 0 }

    func cancel() {
        lock.lock()
        cancellations += 1
        lock.unlock()
    }
}

@MainActor
private func recordedPlaybackStream<Value>(
    _ type: Value.Type,
    state: TestPlaybackObservationState,
    bufferingPolicy: AsyncStream<Value>.Continuation.BufferingPolicy = .unbounded
) -> (AsyncStream<Value>, AsyncStream<Value>.Continuation) {
    var captured: AsyncStream<Value>.Continuation!
    let stream = AsyncStream<Value>(bufferingPolicy: bufferingPolicy) { continuation in
        captured = continuation
        continuation.onTermination = { _ in state.cancel() }
    }
    return (stream, captured)
}

/// The native player is used only as a layer identity. Commands never start
/// native playback or load its item, so fixtures need no playable media files.
@MainActor
final class TestPlaybackPlayer: PlaybackPlayer {
    enum Command: Equatable {
        case volume(Float)
        case replaceItem(ObjectIdentifier?)
        case play
        case pause
        case cancelPendingSeeks
        case rebuildPlayer
    }

    struct SeekRequest {
        let time: CMTime
        let precise: Bool
        let item: AVPlayerItem?
        let player: AVPlayer
        var completion: CheckedContinuation<Bool, Never>?
        var cancellationRequested = false
        var hasReturned = false
    }

    struct DurationObservation {
        let item: AVPlayerItem
        let state: TestPlaybackObservationState
        let handler: @MainActor (Double) -> Void
    }

    struct TimeObservation {
        let interval: Double
        let player: AVPlayer
        let state: TestPlaybackObservationState
        let handler: @MainActor (Double) -> Void
    }

    struct EndObservation {
        let item: AVPlayerItem
        let state: TestPlaybackObservationState
        let handler: @MainActor () -> Void
    }

    struct StatusObservation {
        let state: TestPlaybackObservationState
        let handler: @MainActor (AVPlayer.TimeControlStatus) -> Void
    }

    struct PlayerStatusObservation {
        let player: AVPlayer
        let state: TestPlaybackObservationState
        let handler: @MainActor (AVPlayer.Status, Error?) -> Void
    }

    struct ItemStatusObservation {
        let item: AVPlayerItem
        let state: TestPlaybackObservationState
        let handler: @MainActor (AVPlayerItem.Status, Error?) -> Void
    }

    struct FailureToEndObservation {
        let item: AVPlayerItem
        let state: TestPlaybackObservationState
        let handler: @MainActor (Error?) -> Void
    }

    struct SuspensionObservation {
        let state: TestPlaybackObservationState
        let handler: @MainActor () -> Void
    }

    struct MediaServicesResetObservation {
        let state: TestPlaybackObservationState
        let handler: @MainActor () -> Void
    }

    private(set) var player = AVPlayer()
    var volume: Float = 1 {
        didSet {
            player.volume = volume
            commands.append(.volume(volume))
        }
    }
    private var storedCurrentItem: AVPlayerItem?
    private(set) var currentItemReadCount = 0
    var currentItem: AVPlayerItem? {
        currentItemReadCount += 1
        return storedCurrentItem
    }
    var currentTime: CMTime = .zero
    private(set) var status: AVPlayer.Status = .readyToPlay
    private(set) var timeControlStatus: AVPlayer.TimeControlStatus = .paused
    var initialItemStatus: AVPlayerItem.Status = .readyToPlay
    var initialItemError: Error?
    var updatesStatusForCommands = true
    private(set) var playerError: Error?
    private(set) var itemStatusReadCount = 0
    private var isFinishing = false
    private var streamFinishes: [() -> Void] = []
    private var itemStatuses: [ObjectIdentifier: (AVPlayerItem.Status, Error?)] = [:]
    private(set) var commands: [Command] = []
    private(set) var replacedItems: [AVPlayerItem?] = []
    private(set) var playVolumes: [Float] = []
    private(set) var pauseCount = 0
    private(set) var cancellationRequestCount = 0
    private(set) var rebuildCount = 0
    private(set) var seeks: [SeekRequest] = []
    private(set) var durationObservations: [DurationObservation] = []
    private(set) var timeObservations: [TimeObservation] = []
    private(set) var endObservations: [EndObservation] = []
    private(set) var statusObservations: [StatusObservation] = []
    private(set) var playerStatusObservations: [PlayerStatusObservation] = []
    private(set) var itemStatusObservations: [ItemStatusObservation] = []
    private(set) var failureToEndObservations: [FailureToEndObservation] = []
    private(set) var suspensionObservations: [SuspensionObservation] = []
    private(set) var mediaServicesResetObservations: [MediaServicesResetObservation] = []

    var activeItemObservationCount: Int {
        durationObservations.filter { !$0.state.isCancelled }.count
            + timeObservations.filter { !$0.state.isCancelled }.count
            + endObservations.filter { !$0.state.isCancelled }.count
            + itemStatusObservations.filter { !$0.state.isCancelled }.count
            + failureToEndObservations.filter { !$0.state.isCancelled }.count
    }

    var itemObservationCancellationCounts: [Int] {
        durationObservations.map { $0.state.cancellationCount }
            + timeObservations.map { $0.state.cancellationCount }
            + endObservations.map { $0.state.cancellationCount }
            + itemStatusObservations.map { $0.state.cancellationCount }
            + failureToEndObservations.map { $0.state.cancellationCount }
    }

    func replaceCurrentItem(with item: AVPlayerItem?) {
        storedCurrentItem = item
        currentTime = .zero
        if let item, itemStatuses[ObjectIdentifier(item)] == nil {
            itemStatuses[ObjectIdentifier(item)] = (initialItemStatus, initialItemError)
        }
        replacedItems.append(item)
        commands.append(.replaceItem(item.map { ObjectIdentifier($0) }))
    }

    func rebuildPlayer() {
        pause()
        cancelPendingSeeks()
        replaceCurrentItem(with: nil)
        player = AVPlayer()
        status = .readyToPlay
        playerError = nil
        rebuildCount += 1
        commands.append(.rebuildPlayer)
    }

    func play() {
        playVolumes.append(volume)
        commands.append(.play)
        if updatesStatusForCommands { emitTimeControlStatus(.playing) }
    }

    func pause() {
        pauseCount += 1
        commands.append(.pause)
        if updatesStatusForCommands { emitTimeControlStatus(.paused) }
    }

    func cancelPendingSeeks() {
        cancellationRequestCount += 1
        commands.append(.cancelPendingSeeks)
        for index in seeks.indices where seeks[index].completion != nil {
            seeks[index].cancellationRequested = true
        }
        // Keep callbacks available to simulate delivery that was already queued
        // when cancellation occurred. Tests choose the completion order/result.
    }

    func seek(to time: CMTime, precise: Bool) async -> Bool {
        guard !Task.isCancelled, !isFinishing else { return false }
        let index = seeks.count
        defer { seeks[index].hasReturned = true }
        let finished = await withCheckedContinuation { continuation in
            seeks.append(SeekRequest(time: time, precise: precise, item: currentItem, player: player, completion: continuation))
        }
        return finished && !Task.isCancelled
    }

    @discardableResult
    func completeSeek(at index: Int, finished: Bool, resolvedTime: CMTime? = nil) -> Bool {
        guard seeks.indices.contains(index), let completion = seeks[index].completion else { return false }
        let request = seeks[index]
        seeks[index].completion = nil
        if finished, !request.cancellationRequested,
           let item = request.item, currentItem === item, player === request.player {
            currentTime = resolvedTime ?? request.time
        }
        completion.resume(returning: finished)
        return true
    }

    func error(for item: AVPlayerItem) -> Error? {
        if let value = itemStatuses[ObjectIdentifier(item)] { return value.1 }
        return initialItemError
    }

    func status(of item: AVPlayerItem) -> AVPlayerItem.Status {
        itemStatusReadCount += 1
        return itemStatuses[ObjectIdentifier(item)]?.0 ?? initialItemStatus
    }

    func durationValues(of item: AVPlayerItem) -> AsyncStream<Double> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(Double.self, state: state, bufferingPolicy: .bufferingNewest(1))
        durationObservations.append(DurationObservation(item: item, state: state, handler: { continuation.yield($0) }))
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func timeValues(every interval: Double) -> AsyncStream<Double> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(Double.self, state: state, bufferingPolicy: .bufferingNewest(1))
        timeObservations.append(TimeObservation(interval: interval, player: player, state: state, handler: { continuation.yield($0) }))
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func timeControlStatusValues() -> AsyncStream<AVPlayer.TimeControlStatus> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(AVPlayer.TimeControlStatus.self, state: state, bufferingPolicy: .bufferingNewest(1))
        statusObservations.append(StatusObservation(state: state, handler: { continuation.yield($0) }))
        continuation.yield(timeControlStatus)
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func playerStatusValues() -> AsyncStream<AVPlayer.Status> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(AVPlayer.Status.self, state: state, bufferingPolicy: .bufferingNewest(1))
        playerStatusObservations.append(PlayerStatusObservation(player: player, state: state, handler: { status, _ in
            continuation.yield(status)
        }))
        continuation.yield(status)
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func itemStatusValues(of item: AVPlayerItem) -> AsyncStream<AVPlayerItem.Status> {
        let state = TestPlaybackObservationState()
        let value = itemStatuses[ObjectIdentifier(item)] ?? (initialItemStatus, initialItemError)
        itemStatuses[ObjectIdentifier(item)] = value
        let (stream, continuation) = recordedPlaybackStream(AVPlayerItem.Status.self, state: state, bufferingPolicy: .bufferingNewest(1))
        itemStatusObservations.append(ItemStatusObservation(item: item, state: state, handler: { status, _ in
            continuation.yield(status)
        }))
        continuation.yield(value.0)
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func failuresToEnd(of item: AVPlayerItem) -> AsyncStream<PlaybackFailure> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(PlaybackFailure.self, state: state)
        failureToEndObservations.append(FailureToEndObservation(item: item, state: state, handler: {
            continuation.yield(PlaybackFailure(error: $0))
        }))
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func endEvents(of item: AVPlayerItem) -> AsyncStream<Void> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(Void.self, state: state)
        endObservations.append(EndObservation(item: item, state: state, handler: { continuation.yield(()) }))
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func suspensionEvents() -> AsyncStream<Void> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(Void.self, state: state)
        suspensionObservations.append(SuspensionObservation(state: state, handler: { continuation.yield(()) }))
        streamFinishes.append { continuation.finish() }
        return stream
    }

    func mediaServicesResetEvents() -> AsyncStream<Void> {
        let state = TestPlaybackObservationState()
        let (stream, continuation) = recordedPlaybackStream(Void.self, state: state)
        mediaServicesResetObservations.append(MediaServicesResetObservation(state: state, handler: { continuation.yield(()) }))
        streamFinishes.append { continuation.finish() }
        return stream
    }

    /// Unfinished awaits deliberately survive cancellation so tests can inject
    /// late native results. Teardown completes them to avoid leaked tasks.
    func finishPendingWork() {
        isFinishing = true
        for index in seeks.indices { _ = completeSeek(at: index, finished: false) }
        streamFinishes.forEach { $0() }
        streamFinishes.removeAll()
    }

    func emitTimeControlStatus(_ status: AVPlayer.TimeControlStatus, includingCancelled: Bool = false) {
        timeControlStatus = status
        for observation in statusObservations where includingCancelled || !observation.state.isCancelled {
            observation.handler(status)
        }
    }

    func emitPlayerStatus(
        _ status: AVPlayer.Status,
        error: Error? = nil,
        for observedPlayer: AVPlayer? = nil,
        includingCancelled: Bool = false
    ) {
        let observedPlayer = observedPlayer ?? player
        if observedPlayer === player {
            self.status = status
            playerError = error
        }
        for observation in playerStatusObservations
            where observation.player === observedPlayer && (includingCancelled || !observation.state.isCancelled) {
            observation.handler(status, error)
        }
    }

    func emitItemStatus(
        _ status: AVPlayerItem.Status,
        for item: AVPlayerItem,
        error: Error? = nil,
        includingCancelled: Bool = false
    ) {
        itemStatuses[ObjectIdentifier(item)] = (status, error)
        for observation in itemStatusObservations
            where observation.item === item && (includingCancelled || !observation.state.isCancelled) {
            observation.handler(status, error)
        }
    }

    func emitFailureToEnd(for item: AVPlayerItem, error: Error? = nil, includingCancelled: Bool = false) {
        for observation in failureToEndObservations
            where observation.item === item && (includingCancelled || !observation.state.isCancelled) {
            observation.handler(error)
        }
    }

    func emitSuspension(includingCancelled: Bool = false) {
        for observation in suspensionObservations where includingCancelled || !observation.state.isCancelled {
            observation.handler()
        }
    }

    func emitMediaServicesReset(includingCancelled: Bool = false) {
        // Session observations belong to the playback owner, not to one native
        // player. Rebuilding the player must not cancel or duplicate them.
        for observation in mediaServicesResetObservations where includingCancelled || !observation.state.isCancelled {
            observation.handler()
        }
    }

    func emitDuration(_ seconds: Double, includingCancelled: Bool = false) {
        for observation in durationObservations where includingCancelled || !observation.state.isCancelled {
            observation.handler(seconds)
        }
    }

    func emitTime(_ seconds: Double, every interval: Double, includingCancelled: Bool = false) {
        let observations = timeObservations.filter {
            $0.interval == interval && (includingCancelled || !$0.state.isCancelled)
        }
        // Broadcasts may include both current and canceled callbacks. Advance
        // the clock only when a current native player's active observer receives
        // the event. Calling a captured handler directly injects stale delivery
        // without changing the current player's actual time.
        if observations.contains(where: { !$0.state.isCancelled && $0.player === player }) {
            currentTime = CMTime(seconds: seconds, preferredTimescale: 600)
        }
        for observation in observations {
            observation.handler(seconds)
        }
    }

    func emitEnd(for item: AVPlayerItem, includingCancelled: Bool = false) {
        for observation in endObservations
            where observation.item === item && (includingCancelled || !observation.state.isCancelled) {
            observation.handler()
        }
    }
}

@MainActor
final class TestPlaybackAudioSession: PlaybackAudioSession {
    var activationError: Error?
    var deactivationError: Error?
    var configurationResetError: Error?
    private(set) var activationCount = 0
    private(set) var deactivationCount = 0
    private(set) var configurationResetCount = 0

    func resetConfiguration() throws {
        configurationResetCount += 1
        if let configurationResetError { throw configurationResetError }
    }

    func activate() throws {
        activationCount += 1
        if let activationError { throw activationError }
    }

    func deactivate() throws {
        deactivationCount += 1
        if let deactivationError { throw deactivationError }
    }
}

@MainActor
final class TestPlaybackProgressStore: PlaybackProgressStore {
    struct LoadRequest {
        let episode: TelevisionEpisode
        var completion: CheckedContinuation<Double?, Error>?
        var hasReturned = false
    }

    struct ResetRequest {
        let episode: TelevisionEpisode
        var completion: CheckedContinuation<Void, Error>?
        var hasReturned = false
    }

    struct SavedPosition {
        let episode: TelevisionEpisode
        let seconds: Double
    }

    var holdsResets = false
    private var isFinishing = false
    private(set) var loadRequests: [LoadRequest] = []
    private(set) var resetRequests: [ResetRequest] = []
    private(set) var savedPositions: [SavedPosition] = []
    private(set) var selectedEpisodes: [TelevisionEpisode] = []

    func loadPosition(for episode: TelevisionEpisode) async throws -> Double? {
        try Task.checkCancellation()
        guard !isFinishing else { throw CancellationError() }
        let index = loadRequests.count
        defer { loadRequests[index].hasReturned = true }
        return try await withCheckedThrowingContinuation { continuation in
            loadRequests.append(LoadRequest(episode: episode, completion: continuation))
        }
    }

    func savePosition(_ seconds: Double, for episode: TelevisionEpisode) async throws {
        try Task.checkCancellation()
        guard !isFinishing else { throw CancellationError() }
        savedPositions.append(SavedPosition(episode: episode, seconds: seconds))
    }

    func resetPosition(for episode: TelevisionEpisode) async throws {
        try Task.checkCancellation()
        guard !isFinishing else { throw CancellationError() }
        let index = resetRequests.count
        defer { resetRequests[index].hasReturned = true }
        try await withCheckedThrowingContinuation { continuation in
            resetRequests.append(ResetRequest(episode: episode, completion: continuation))
            if !holdsResets { _ = completeReset(at: index) }
        }
    }

    func selectEpisode(_ episode: TelevisionEpisode) async throws {
        try Task.checkCancellation()
        guard !isFinishing else { throw CancellationError() }
        selectedEpisodes.append(episode)
    }

    /// Plain files complete immediately; their IDs record the order of requests.
    private(set) var fileLoads: [URL] = []
    private(set) var fileSaves: [URL] = []
    private(set) var fileResets: [URL] = []

    func loadPosition(for file: TelevisionMediaFile) async throws -> Double? {
        fileLoads.append(file.id)
        return file.timeWatched
    }

    func savePosition(_ seconds: Double, for file: TelevisionMediaFile) async throws {
        fileSaves.append(file.id)
    }

    func resetPosition(for file: TelevisionMediaFile) async throws {
        fileResets.append(file.id)
    }

    @discardableResult
    func completeLoad(at index: Int, with result: Result<Double?, Error>) -> Bool {
        guard loadRequests.indices.contains(index), let completion = loadRequests[index].completion else { return false }
        loadRequests[index].completion = nil
        completion.resume(with: result)
        return true
    }

    @discardableResult
    func completeReset(at index: Int, with result: Result<Void, Error> = .success(())) -> Bool {
        guard resetRequests.indices.contains(index), let completion = resetRequests[index].completion else { return false }
        resetRequests[index].completion = nil
        completion.resume(with: result)
        return true
    }

    func finishPendingWork() {
        isFinishing = true
        for index in loadRequests.indices { _ = completeLoad(at: index, with: .failure(CancellationError())) }
        for index in resetRequests.indices { _ = completeReset(at: index, with: .failure(CancellationError())) }
    }
}

final class PlaybackTestDefaults {
    let suiteName: String
    let userDefaults: UserDefaults

    init(volume: Double = 0.5) {
        let suiteName = "com.muttniks.art2slop.tests.playback." + UUID().uuidString
        let userDefaults = UserDefaults(suiteName: suiteName)!
        self.suiteName = suiteName
        self.userDefaults = userDefaults
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults.set(volume, forKey: "volumeSetting")
    }

    func close() {
        userDefaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
final class PlaybackTestFixture {
    let defaults: PlaybackTestDefaults
    let volumeSettings: PlaybackVolumeSettings
    let transport: TestPlaybackPlayer
    let store: TestPlaybackProgressStore
    let audioSession: TestPlaybackAudioSession
    let model: PlaybackModel

    init(volume: Double = 0.5, playTimeClock: TestPlayTimeClock? = nil) {
        let defaults = PlaybackTestDefaults(volume: volume)
        let volumeSettings = PlaybackVolumeSettings(userDefaults: defaults.userDefaults)
        let transport = TestPlaybackPlayer()
        let store = TestPlaybackProgressStore()
        let audioSession = TestPlaybackAudioSession()
        self.defaults = defaults
        self.volumeSettings = volumeSettings
        self.transport = transport
        self.store = store
        self.audioSession = audioSession
        let clock: @MainActor () -> ContinuousClock.Instant
        if let playTimeClock {
            clock = { playTimeClock.now }
        } else {
            clock = { ContinuousClock.now }
        }
        self.model = PlaybackModel(
            volumeSettings: volumeSettings,
            transport: transport,
            progressStore: store,
            audioSession: audioSession,
            playTimeClock: clock
        )
    }

    func close() {
        model.stop()
        transport.finishPendingWork()
        store.finishPendingWork()
        defaults.close()
    }
}

/// An empty in-memory library, for fixtures whose data manager is never read.
@MainActor
func makeTestLibraryContainer() -> ModelContainer {
    do {
        return try TelevisionLibraryStore.makeContainer(at: nil)
    } catch {
        preconditionFailure("An in-memory library must open: \(error)")
    }
}

/// A monotonic clock that only moves when a test advances it.
@MainActor
final class TestPlayTimeClock {
    private(set) var now = ContinuousClock.now

    func advance(by duration: Duration) {
        now = now.advanced(by: duration)
    }
}

/// A plain video named like a clip rather than an episode.
func playbackTestMediaFile(_ number: Int) -> TelevisionMediaFile {
    guard let file = TelevisionMediaFile(at: URL(fileURLWithPath: "/playback-fixtures/Playback Clip \(number).mov")) else {
        preconditionFailure("A .mov clip name is a plain video")
    }
    return file
}

func playbackTestEpisode(_ number: Int) -> TelevisionEpisode {
    TelevisionEpisode(
        seriesName: "Playback Test",
        seasonNumber: 1,
        episodeNumber: number,
        localUrl: URL(fileURLWithPath: "/playback-fixtures/Playback-Test-S01E\(number).mp4"),
        timeWatched: nil
    )
}
