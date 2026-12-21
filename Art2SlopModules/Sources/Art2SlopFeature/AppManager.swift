//
//  AppManager.swift
//  art2slop
//
//  Created by Francis Lazenka on 6/13/20.
//  Copyright © 2020 Ware St. All rights reserved.
//

import Foundation
import SwiftUI
import Combine
import ConcurrencySupport
import LocalAnalytics
import Art2SlopSharing
import Art2SlopWrapped
import Art2SlopModel

@MainActor
final class AppManager: ObservableObject {
    enum AppState {
        case loading
        case televisionEpisodeSelection(([TelevisionSeries], [TelevisionEpisode]))
    }

    enum VideoState {
        case loading
        case finished
        case error(Error)
        case playingTelevisionEpisode(TelevisionEpisode)
        case playingMediaFile(TelevisionMediaFile)

        init(playing media: PlaybackMedia) {
            switch media {
            case let .episode(episode): self = .playingTelevisionEpisode(episode)
            case let .file(file): self = .playingMediaFile(file)
            }
        }

        var playingMedia: PlaybackMedia? {
            switch self {
            case let .playingTelevisionEpisode(episode): return .episode(episode)
            case let .playingMediaFile(file): return .file(file)
            case .loading, .finished, .error: return nil
            }
        }
    }

    @Published var appState: AppState = .loading {
        didSet { listingRevision &+= 1 }
    }
    /// Changes whenever a refresh publishes the library, so a screen that
    /// loads its own copy, such as Browse Series, loads it again.
    @Published private(set) var listingRevision = 0
    @Published private(set) var videoState: VideoState = .loading
    @Published private(set) var isPlaybackPresented = false
    @Published private(set) var transcriptFrame: TranscriptFrame?
    @Published private(set) var libraryError: String?
    /// Videos and audio in Documents that are not episodes, by title.
    @Published private(set) var mediaFiles: [TelevisionMediaFile] = []
    /// How far on-device transcription has got; nil until the library is
    /// first indexed, or without content indexing.
    @Published private(set) var transcriptStatus: TelevisionTranscriptStatus?
    /// Changes when the log's input to the home screen's suggestions changes.
    @Published private(set) var analyticsRevision = 0
    @Published private(set) var featurePrompt: TelevisionFeaturePrompt?
    private static let promptQueries = try? TelevisionWrappedQueries()
    private var shownPromptIDs: Set<String> = []
    private var retired = false

    let volumeSettings: PlaybackVolumeSettings
    let playback: PlaybackModel
    let imports: TelevisionImportCoordinator
    private let episodeLibrary: any EpisodePlaybackLibrary
    private let metadataProvider: any TelevisionMetadataProviding
    private let libraryProbing: any TelevisionLibraryProbing
    private var libraryRequest = UUID()
    private var playbackRequest = UUID()
    private var volumeActivityObservation: Task<Void, Never>?
    private var playbackEventsTask: Task<Void, Never>?
    private var importEventsTask: Task<Void, Never>?
    private var autoplayTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var scheduledRefresh: Task<Void, Never>?
    private var documentsWatch: Task<Void, Never>?
    private let contentIndexing: (any TelevisionContentIndexing)?
    private var contentTask: Task<Void, Never>?
    private var needsContentIndexing = false

    var numberOfEpisodesAutoPlayed = 0
    var playHistory = [PlaybackMedia]()

    let dataManager: DataManager
    let analytics: LocalAnalytics?
    let cloud: TelevisionCloud
    private var analyticsObservation: AnyCancellable?
    /// Wrapped's SwiftData snapshot of the analytics log, refreshed after events.
    let wrapped: TelevisionWrappedStore?
    private var analyticsTask: Task<Void, Never>?

    init(
        dataManager: DataManager,
        userDefaults: UserDefaults,
        transport: (any PlaybackPlayer)? = nil,
        progressStore: (any PlaybackProgressStore)? = nil,
        audioSession: (any PlaybackAudioSession)? = nil,
        episodeLibrary: (any EpisodePlaybackLibrary)? = nil,
        metadataProvider: (any TelevisionMetadataProviding)? = nil,
        libraryProbing: (any TelevisionLibraryProbing)? = nil,
        importer: (any TelevisionImporting)? = nil,
        analytics: LocalAnalytics? = nil,
        wrapped: TelevisionWrappedStore? = nil,
        playTimeClock: (@MainActor () -> ContinuousClock.Instant)? = nil,
        contentIndexing: (any TelevisionContentIndexing)? = nil,
        server: URL? = nil
    ) {
        self.dataManager = dataManager
        self.analytics = analytics
        self.cloud = TelevisionCloud(
            defaults: userDefaults, server: server, credentials: .shared,
            log: analytics, uploadLibrary: { try await TelevisionContentService.shared.uploadLibrary() }
        )
        self.wrapped = wrapped
        self.episodeLibrary = episodeLibrary ?? DataManagerEpisodePlaybackLibrary(dataManager: dataManager)
        self.metadataProvider = metadataProvider ?? DataManagerTelevisionMetadataProvider(dataManager: dataManager)
        self.libraryProbing = libraryProbing ?? DataManagerLibraryProbing(dataManager: dataManager)
        self.contentIndexing = contentIndexing
        self.imports = TelevisionImportCoordinator(
            importer: importer ?? TelevisionFileImporter(documentsDirectory: dataManager.documentsDirectory)
        )
        let volumeSettings = PlaybackVolumeSettings(userDefaults: userDefaults)
        self.volumeSettings = volumeSettings
        self.playback = PlaybackModel(
            volumeSettings: volumeSettings,
            transport: transport ?? AVPlaybackPlayer(),
            progressStore: progressStore ?? DataManagerPlaybackProgressStore(dataManager: dataManager),
            audioSession: audioSession ?? SystemPlaybackAudioSession(),
            playTimeClock: playTimeClock ?? { ContinuousClock.now }
        )
        let playbackEvents = playback.events()
        if let analytics {
            analyticsObservation = NotificationCenter.default.publisher(for: .televisionEventStored, object: analytics)
                .receive(on: DispatchQueue.main)
                .sink { [weak cloud] _ in cloud?.eventsChanged() }
        }
        playbackEventsTask = Task { [weak self] in
            for await event in playbackEvents {
                guard !Task.isCancelled, let self else { return }
                self.receivePlaybackEvent(event)
            }
        }
        let volumeChanges = volumeSettings.$volume.dropFirst().bufferedValues(bufferingPolicy: .bufferingNewest(1))
        volumeActivityObservation = Task { [weak self] in
            for await _ in volumeChanges {
                guard !Task.isCancelled, let self else { return }
                if self.isPlaybackPresented { self.onUserInteraction(context: .playingVideo) }
            }
        }
        let libraryChanges = imports.$libraryRevision.dropFirst().bufferedValues(bufferingPolicy: .bufferingNewest(1))
        importEventsTask = Task { [weak self] in
            for await _ in libraryChanges {
                guard !Task.isCancelled, let self else { return }
                self.refreshTelevisionEpisodes()
            }
        }
    }

    private func receivePlaybackEvent(_ event: PlaybackModel.PlaybackEvent) {
        switch event {
        case let .ended(media, session):
            guard session == playback.sessionID,
                  let current = videoState.playingMedia,
                  current.id == media.id else { return }
            playNextTelevisionEpisodeIfNeeded()
        case let .recoveryRequired(media, session):
            guard session == playback.sessionID else { return }
            // A transport reset can happen while the editor is open.
            beginPlaybackRequest(frame: transcriptFrame?.url == media.id ? transcriptFrame : nil)
            if isPlaybackPresented { videoState = VideoState(playing: media) }
        case let .played(media, seconds):
            logAnalytics(media.playTimeEvent(seconds: seconds))
        case .playPause:
            logAnalytics(.playPause, refresh: .featurePrompt)
        }
    }

    /// A search selection belongs to one request, even when the same file
    /// is replayed or the player stays on screen through autoplay.
    private func beginPlaybackRequest(frame: TranscriptFrame? = nil) {
        playbackRequest = UUID()
        autoplayTask?.cancel()
        autoplayTask = nil
        transcriptFrame = frame
    }

    func startPlayback(_ episode: TelevisionEpisode) {
        startPlayback(.episode(episode))
    }

    func startPlayback(_ file: TelevisionMediaFile) {
        startPlayback(.file(file))
    }

    func startPlayback(_ media: PlaybackMedia, from match: TelevisionSaidMatch? = nil) {
        if let match, match.document.localURL != media.localUrl { return }
        beginPlaybackRequest(frame: match.flatMap { $0.frame(for: media) })
        onUserInteraction(context: .startingVideo)
        videoState = VideoState(playing: media)
        logAnalytics(media.startEvent(origin: .manual))
        if let match {
            playback.load(media, startingAt: match.playbackStart)
        } else {
            playback.load(media)
        }
        // Present the already-configured session. View appearance must not
        // start playback or publish state back into its presentation owner.
        isPlaybackPresented = true
    }

    /// Record what was chosen from Up Next, why it was suggested and where it was in the list.
    func recordSuggestionChoice(_ suggestion: TelevisionWatchSuggestion, position: Int) {
        let itemID: String
        switch suggestion.media {
        case let .episode(episode):
            let code = String(format: "S%02dE%02d", episode.seasonNumber, episode.episodeNumber)
            itemID = "\(episode.seriesName) \(code)"
        case let .file(file):
            itemID = file.title
        }
        logAnalytics(.selectContent(
            source: .upNext, contentType: suggestion.media.episode == nil ? .media : .episode,
            itemID: itemID, seriesName: suggestion.media.episode?.seriesName,
            suggestionReason: suggestion.reason, position: position, ranking: .upNext3
        ))
    }

    func recordLaunch() {
        logAnalytics(.appLaunch, refresh: .featurePrompt)
    }

    /// Only an explicit Settings tap can request this sheet. It never
    /// competes with the one-time feature tips on the library or player.
    func requestSignOutPrompt() async -> TelevisionFeaturePrompt? {
        guard let analytics, let queries = Self.promptQueries, !retired else { return nil }
        let occurredAt = Date()
        let previous = analyticsTask
        let tap = Task {
            await previous?.value
            try await analytics.logTelevisionEvent(.signOutRequested, at: occurredAt)
            return try await queries.signOutPrompt(from: analytics)
        }
        analyticsTask = Task { _ = await tap.result }
        return try? await tap.value
    }

    func signOutPromptAppeared(_ prompt: TelevisionFeaturePrompt) {
        logAnalytics(.featurePromptShown(promptID: prompt.id), refresh: .none)
    }

    func toggleFollow(_ seriesName: String) {
        guard let added = cloud.toggleFollow(seriesName) else { return }
        if added {
            logAnalytics(.followShow(seriesName: seriesName), refresh: .featurePrompt)
        } else {
            logAnalytics(.unfollowShow(seriesName: seriesName), refresh: .none)
        }
    }

    /// Keep a pending prompt stable until dismissal. Only an actual appearance
    /// consumes it, even if another presentation delayed the sheet.
    func featurePromptAppeared(_ prompt: TelevisionFeaturePrompt) {
        guard featurePrompt?.id == prompt.id, shownPromptIDs.insert(prompt.id).inserted else { return }
        logAnalytics(.featurePromptShown(promptID: prompt.id), refresh: .none)
    }

    func dismissFeaturePrompt() {
        guard let id = featurePrompt?.id, shownPromptIDs.contains(id) else { return }
        featurePrompt = nil
        // If two rules qualified at once, preserve their SQL priority and
        // present the next eligible tip only after the first one closes.
        guard let analytics else { return }
        let previous = analyticsTask
        analyticsTask = Task { [weak self] in
            await previous?.value
            try? await self?.checkFeaturePrompt(in: analytics)
        }
    }

    private func checkFeaturePrompt(in analytics: LocalAnalytics) async throws {
        var excluded = shownPromptIDs
        if cloud.user.username != nil { excluded.insert("account_username") }
        guard !retired, featurePrompt == nil, let queries = Self.promptQueries,
              let prompt = try await queries.featurePrompt(from: analytics, excluding: excluded),
              !retired, featurePrompt == nil,
              prompt.id != "account_username" || cloud.user.username == nil,
              !shownPromptIDs.contains(prompt.id) else { return }
        featurePrompt = prompt
    }

    private enum AnalyticsRefresh { case reports, featurePrompt, none }

    /// Check the relevant queries after the write, in event order. Button
    /// taps need neither a new Wrapped snapshot nor a new Up Next ranking.
    private func logAnalytics(_ event: TrackingEvent, refresh: AnalyticsRefresh = .reports) {
        guard !retired, let analytics else { return }
        let occurredAt = Date()
        let previous = analyticsTask
        let wrapped = wrapped
        analyticsTask = Task { [weak self] in
            await previous?.value
            do {
                try await analytics.logTelevisionEvent(event, at: occurredAt)
                switch refresh {
                case .reports:
                    wrapped?.scheduleRefresh()
                    self?.analyticsRevision &+= 1
                case .featurePrompt:
                    try await self?.checkFeaturePrompt(in: analytics)
                case .none:
                    break
                }
            } catch {
                print("Local analytics failed: \(error)")
            }
        }
    }

    /// Test barrier for analytics writes already accepted.
    func flushAnalytics() async { await analyticsTask?.value }

    /// Detach producers first. Playback deliberately finishes its queued
    /// progress writes even after its UI goes away.
    func stopForSignOut() {
        retired = true
        analyticsObservation?.cancel()
        volumeActivityObservation?.cancel()
        playbackEventsTask?.cancel()
        importEventsTask?.cancel()
        documentsWatch?.cancel()
        scheduledRefresh?.cancel()
        refreshTask?.cancel()
        contentTask?.cancel()
        stopPlayback()
        playHistory.removeAll()
        featurePrompt = nil
        shownPromptIDs.removeAll()
    }

    func finishPendingWrites() async throws {
        await playback.flushProgressWrites()
        await refreshTask?.value
        await contentTask?.value
        await imports.finishPendingImports()
        await analyticsTask?.value
        await wrapped?.stopForSignOut()
        try await analytics?.eraseForSignOut()
    }

    func stopPlayback() {
        beginPlaybackRequest()
        isPlaybackPresented = false
        playback.stop()
        videoState = .loading
    }

    func playNextTelevisionEpisodeIfNeeded() {
        guard isPlaybackPresented, let completed = videoState.playingMedia else { return }
        beginPlaybackRequest()
        let request = playbackRequest
        let session = playback.sessionID
        videoState = .loading
        playHistory.append(completed)
        logAnalytics(completed.finishEvent)
        numberOfEpisodesAutoPlayed += 1
        let playback = playback
        let library = episodeLibrary
        autoplayTask = Task { [weak self, playback, library] in
            // The owner enqueued completion's reset behind every older progress
            // write before publishing the end event. UI cancellation never
            // cancels those writes; only the optional next-episode work stops.
            await playback.flushProgressWrites()
            guard !Task.isCancelled, self?.isPlaybackPresented == true,
                  self?.playbackRequest == request, playback.sessionID == session else { return }
            if (self?.numberOfEpisodesAutoPlayed ?? 0) > 2 {
                self?.numberOfEpisodesAutoPlayed = 0
                playback.stop()
                self?.videoState = .finished
                return
            }
            do {
                let next: PlaybackMedia?
                switch completed {
                case let .episode(completedEpisode):
                    let episodes = try await library.loadEpisodes().sorted {
                        if $0.seriesName != $1.seriesName { return $0.seriesName < $1.seriesName }
                        if $0.seasonNumber != $1.seasonNumber { return $0.seasonNumber < $1.seasonNumber }
                        return $0.episodeNumber < $1.episodeNumber
                    }
                    if let index = episodes.firstIndex(where: { $0.id == completedEpisode.id }),
                       episodes.indices.contains(index + 1) {
                        next = .episode(episodes[index + 1])
                    } else {
                        next = episodes.first.map(PlaybackMedia.episode)
                    }
                case let .file(completedFile):
                    // Plain files play in library order, like a playlist.
                    let files = try await library.loadMediaFiles()
                    if let index = files.firstIndex(where: { $0.id == completedFile.id }),
                       files.indices.contains(index + 1) {
                        next = .file(files[index + 1])
                    } else {
                        next = files.first.map(PlaybackMedia.file)
                    }
                }
                guard !Task.isCancelled, let self, self.isPlaybackPresented,
                      self.playbackRequest == request, playback.sessionID == session else { return }
                guard let next else {
                    playback.stop()
                    self.videoState = .finished
                    return
                }
                self.videoState = VideoState(playing: next)
                self.logAnalytics(next.startEvent(origin: .autoplay))
                playback.load(next)
            } catch {
                guard !Task.isCancelled, let self, self.isPlaybackPresented,
                      self.playbackRequest == request, playback.sessionID == session else { return }
                playback.stop()
                self.videoState = .error(error)
            }
        }
    }

    enum UserInteractionContext {
        case playingVideo
        case startingVideo
    }

    func onUserInteraction(context: UserInteractionContext) {
        switch context {
        case .startingVideo:
            self.numberOfEpisodesAutoPlayed = 0
            self.playHistory.removeAll()
        case .playingVideo:
            self.numberOfEpisodesAutoPlayed = 0
        }
    }

    func onReplayRequest() {
        // A delayed hardware/mock click must not start an invisible player.
        // The finished screen remains a valid replay destination while presented.
        guard isPlaybackPresented else { return }
        let nextVideoToPlay: PlaybackMedia?
        if playHistory.indices.contains(1) {
            nextVideoToPlay = playHistory[1]
        } else {
            nextVideoToPlay = playHistory.first
        }
        if let nextVideoToPlay = nextVideoToPlay {
            beginPlaybackRequest()
            onUserInteraction(context: .startingVideo)
            self.videoState = VideoState(playing: nextVideoToPlay)
            logAnalytics(nextVideoToPlay.startEvent(origin: .replay))
            playback.load(nextVideoToPlay, resumeFromSavedPosition: false)
        }
    }

    /// Explicit refresh supersedes an earlier request. A view's task and
    /// refreshable action can instead share the currently running refresh.
    @discardableResult
    func refreshTelevisionEpisodes() -> Task<Void, Never> { startLibraryRefresh() }

    func refreshLibrary() async {
        if refreshTask == nil { startLibraryRefresh() }
        await refreshTask?.value
    }

    @discardableResult
    private func startLibraryRefresh() -> Task<Void, Never> {
        guard !retired else { return Task {} }
        libraryRequest = UUID()
        let request = libraryRequest
        refreshTask?.cancel()
        libraryError = nil
        let library = episodeLibrary
        let metadata = metadataProvider
        let probing = libraryProbing
        let task = Task { [weak self, library, metadata, probing] in
            defer {
                if self?.libraryRequest == request { self?.refreshTask = nil }
            }
            do {
                let episodes = try await library.loadEpisodes()
                guard !Task.isCancelled, self?.libraryRequest == request else { return }
                self?.appState = .televisionEpisodeSelection(([], episodes))
                do {
                    let files = try await library.loadMediaFiles()
                    guard !Task.isCancelled, self?.libraryRequest == request else { return }
                    self?.mediaFiles = files
                } catch {
                    // Episodes stay usable when the file records cannot be read.
                    guard !Task.isCancelled, let self, self.libraryRequest == request else { return }
                    self.libraryError = error.localizedDescription
                }
                do {
                    let (series, enriched) = try await metadata.loadDetails(for: episodes)
                    guard !Task.isCancelled, let self, self.libraryRequest == request else { return }
                    let detailsByURL = Dictionary(enriched.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                    let merged = episodes.map { episode -> TelevisionEpisode in
                        guard let details = detailsByURL[episode.id] else { return episode }
                        var result = episode
                        result.title = details.title
                        result.summary = details.summary
                        return result
                    }
                    self.appState = .televisionEpisodeSelection((series, merged))
                } catch {
                    guard !Task.isCancelled, self?.libraryRequest == request else { return }
                    print("Error getting television episode details: \(error.localizedDescription)")
                }
                // What AVFoundation finds in new files comes after the listing,
                // so the library shows at once. A pass that recorded something
                // lists the library again to show it; a file still being
                // written is probed once it settles.
                guard !Task.isCancelled, self?.libraryRequest == request else { return }
                do {
                    let pass = try await probing.probePendingMedia()
                    guard !Task.isCancelled, let self, self.libraryRequest == request else { return }
                    if pass.recorded {
                        self.startLibraryRefresh()
                    } else {
                        if pass.isWaiting {
                            self.scheduleRefresh(after: .seconds(TelevisionProbePass.settleInterval))
                        }
                        // The library has settled: transcripts and search follow it.
                        self.indexContent()
                    }
                } catch {
                    guard !Task.isCancelled, self?.libraryRequest == request else { return }
                    print("Error probing new media: \(error.localizedDescription)")
                }
            } catch {
                guard !Task.isCancelled, let self, self.libraryRequest == request else { return }
                self.libraryError = error.localizedDescription
                if case .loading = self.appState { self.appState = .televisionEpisodeSelection(([], [])) }
            }
        }
        refreshTask = task
        return task
    }

    /// Mirrors the settled library into the content store and transcribes
    /// what waits, off the listing's path. A refresh that settles while this
    /// runs runs it again afterwards, so a new file is not missed.
    private func indexContent() {
        guard !retired, let contentIndexing else { return }
        guard contentTask == nil else {
            needsContentIndexing = true
            return
        }
        needsContentIndexing = false
        contentTask = Task(priority: .utility) { [weak self, contentIndexing] in
            await contentIndexing.indexLibrary(update: { [weak self] status in
                self?.transcriptStatus = status
            }, detailsChanged: { [weak self] in
                // The lists and Browse Series show the new titles and summaries.
                self?.refreshTelevisionEpisodes()
            })
            guard let self else { return }
            self.contentTask = nil
            if self.needsContentIndexing { self.indexContent() }
        }
    }

    /// One refresh once things settle: a burst of folder changes, or a file
    /// that was still being written. A later request replaces an earlier one.
    private func scheduleRefresh(after delay: Duration) {
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.refreshTelevisionEpisodes()
        }
    }

    /// Refreshes the library a second after files are added to, removed from
    /// or renamed in Documents, including by Finder or iTunes while the app is
    /// open. The application starts this; tests do not watch a real folder.
    func watchDocuments() {
        guard documentsWatch == nil, let directory = dataManager.documentsDirectory else { return }
        let changes = TelevisionFolderWatcher.changes(in: directory)
        documentsWatch = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled, let self else { return }
                self.scheduleRefresh(after: .seconds(1))
            }
        }
    }

    deinit {
        volumeActivityObservation?.cancel()
        playbackEventsTask?.cancel()
        importEventsTask?.cancel()
        autoplayTask?.cancel()
        refreshTask?.cancel()
        scheduledRefresh?.cancel()
        documentsWatch?.cancel()
        contentTask?.cancel()
    }
}

extension PlaybackMedia {
    /// Up Next uses the origin to distinguish deliberate starts from autoplay.
    func startEvent(origin: TrackingEvent.Origin) -> TrackingEvent {
        switch self {
        case let .episode(item):
            return .playEpisode(seriesName: item.seriesName, season: item.seasonNumber,
                                episode: item.episodeNumber, origin: origin)
        case let .file(item):
            return .playMedia(mediaKind: item.isAudio ? .audio : .video, mediaTitle: item.title, origin: origin)
        }
    }

    var finishEvent: TrackingEvent {
        switch self {
        case let .episode(item):
            return .episodeFinished(seriesName: item.seriesName, season: item.seasonNumber, episode: item.episodeNumber)
        case let .file(item):
            return .mediaFinished(mediaKind: item.isAudio ? .audio : .video, mediaTitle: item.title)
        }
    }

    /// Wrapped measures listening and watching by the tracks the player found.
    /// An audio-only track in a video file counts as listening.
    func playTimeEvent(seconds: Double) -> TrackingEvent {
        .playbackTime(
            seconds: Int(seconds.rounded()), mediaKind: isAudio ? .audio : .video,
            seriesName: episode?.seriesName, season: episode?.seasonNumber,
            episode: episode?.episodeNumber, mediaTitle: file?.title
        )
    }
}
