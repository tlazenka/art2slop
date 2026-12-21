import SwiftUI
import UIKit
import os
import LocalAnalytics
import SwiftData
import Art2SlopWrapped

/// Package-owned application composition and lifetime. The UIKit entry point
/// forwards scene events without accessing feature internals. Repeated events
/// cross one buffered stream boundary and one retained main-actor consumer.
@MainActor
public final class Art2SlopApplication {
    private enum Event: Sendable {
        case openURLs([URL])
        case becameActive
        case enteredBackground
    }

    // A scene can reconnect or be recreated in the same process.
    private static var didRecordLaunch = false
    private var window: UIWindow?
    private var appManager: AppManager?
    private var flicManager: FlicManager?
    private var startupTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var startupRequest = UUID()
    private var isSigningOut = false
    private var pendingURLs: [URL] = []
    private let events: AsyncStream<Event>
    private let eventContinuation: AsyncStream<Event>.Continuation?
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Scene")

    private let server: URL?

    public init(serverAddress: String? = nil) {
        server = CloudHTTP.configuredServer(address: serverAddress ?? "")
        var continuation: AsyncStream<Event>.Continuation?
        events = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        eventContinuation = continuation
    }

    deinit {
        startupTask?.cancel()
        eventTask?.cancel()
        eventContinuation?.finish()
    }

    public func connect(to windowScene: UIWindowScene, opening urls: [URL]) -> UIWindow {
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = .dark
        self.window = window
        if isSigningOut, startupTask != nil {
            showProgress()
        } else if !isSigningOut, let appManager, let flicManager {
            showLibrary(appManager, flicManager)
        } else {
            startApplication()
        }
        window.makeKeyAndVisible()
        open(urls: urls)
        return window
    }

    private func showLibrary(_ manager: AppManager, _ flic: FlicManager) {
        let root = RootView(appManager: manager, flicManager: flic) { [weak self, weak manager] in
            guard let self, let manager, self.appManager === manager, !self.isSigningOut else { return }
            self.isSigningOut = true
            self.startApplication()
        }
        window?.rootViewController = UIHostingController(rootView: root)
    }

    private func showProgress() {
        window?.rootViewController = UIHostingController(rootView:
            ActivityIndicatorView(text: isSigningOut ? "Signing out…" : "Opening library…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
    }

    /// An interrupted sign-out comes through this same path before opening any
    /// stores. Keep the retry screen in front until every local step succeeds.
    private func finishSignOut(_ storage: TelevisionUserStorage) async throws -> TelevisionUserStorage {
        var storage = storage
        try storage.beginSignOut()
        flicManager?.cancelScan()
        appManager?.stopForSignOut()
        let cloud = appManager?.cloud ?? TelevisionCloud(
            defaults: .standard, server: server, credentials: .shared, log: nil, uploadLibrary: {}
        )
        try await cloud.signOut()
        await TelevisionContentService.shared.stopForSignOut()
        try await appManager?.finishPendingWrites()
        appManager = nil
        flicManager = nil
        PlaybackVolumeSettings.clearPreference(in: .standard)
        TelevisionArtworkCache.shared.clear()
        let fresh = try await Task.detached { [storage] in
            var next = storage
            try next.finishSignOut()
            return next
        }.value
        TelevisionContentService.startFreshSession()
        return fresh
    }

    private func startApplication() {
        startupTask?.cancel()
        let request = UUID()
        startupRequest = request
        showProgress()
        startupTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                var storage = try TelevisionUserStorage()
                if storage.isSigningOut || self?.isSigningOut == true {
                    guard let self else { return }
                    self.isSigningOut = true
                    storage = try await self.finishSignOut(storage)
                    self.isSigningOut = false
                }
                let directory = storage.directory
                let container = try TelevisionLibraryStore.makeContainer(
                    at: directory.appendingPathComponent("TelevisionLibrary.store")
                )
                try Task.checkCancellation()
                guard let self, self.startupRequest == request else { return }
                let dataManager = DataManager(fileManager: .default, container: container, artworkDirectory: storage.artwork)
                // Analytics must never prevent the playable library from opening.
                let analytics: LocalAnalytics?
                do {
                    try FileManager.default.createDirectory(
                        at: directory, withIntermediateDirectories: true
                    )
                    analytics = try LocalAnalytics(
                        path: directory.appendingPathComponent("TelevisionAnalytics.sqlite").path
                    )
                } catch {
                    self.logger.error("Offline analytics unavailable: \(String(describing: error), privacy: .private)")
                    analytics = nil
                }
                // Wrapped's SwiftData snapshot of that log; neither may block playback.
                var wrapped: TelevisionWrappedStore?
                if let analytics {
                    do {
                        wrapped = TelevisionWrappedStore(
                            container: try TelevisionWrappedStore.makeContainer(
                                at: directory.appendingPathComponent("TelevisionWrapped.store")
                            ),
                            analytics: analytics,
                            queries: try TelevisionWrappedQueries()
                        )
                    } catch {
                        self.logger.error("Wrapped unavailable: \(String(describing: error), privacy: .private)")
                    }
                }
                let appManager = AppManager(
                    dataManager: dataManager, userDefaults: .standard, analytics: analytics, wrapped: wrapped,
                    contentIndexing: DataManagerContentIndexing(dataManager: dataManager), server: self.server
                )
                TelevisionContentService.shared.configureCloud(appManager.cloud)
                try? await analytics?.setUserID(appManager.cloud.user.localUserID.uuidString)
                guard self.startupRequest == request, !Task.isCancelled else { return }
                appManager.cloud.start()
                if analytics != nil, !Self.didRecordLaunch {
                    Self.didRecordLaunch = true
                    appManager.recordLaunch()
                }
                appManager.watchDocuments()
                let client = MockFlicClient()
                let flicManager = FlicManager(client: client, simulation: client) { [weak appManager] in
                    appManager?.onReplayRequest()
                }
                self.appManager = appManager
                self.flicManager = flicManager
                self.showLibrary(appManager, flicManager)
                self.open(urls: self.pendingURLs)
                self.pendingURLs.removeAll()
                self.consumeEvents()
            } catch is CancellationError where Task.isCancelled {
                // A discarded scene or a newer retry owns any subsequent UI.
            } catch {
                guard let self, self.startupRequest == request else { return }
                self.startupTask = nil
                self.logger.error("Opening the library failed: \(String(describing: error), privacy: .private)")
                self.window?.rootViewController = UIHostingController(rootView:
                    StartupFailureView(
                        title: self.isSigningOut ? "Sign-out incomplete" : "Could Not Open Library",
                        message: self.isSigningOut
                            ? "Unlock this device and try again to finish clearing local data. Your media files will stay in the library."
                            : error.localizedDescription
                    ) { [weak self] in
                        self?.startApplication()
                    }
                )
            }
        }
    }

    private func consumeEvents() {
        guard eventTask == nil else { return }
        let events = events
        eventTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                guard !self.isSigningOut, let appManager = self.appManager else {
                    if case let .openURLs(urls) = event { self.pendingURLs += urls }
                    continue
                }
                switch event {
                case let .openURLs(urls):
                    appManager.imports.importFiles(urls)
                case .becameActive:
                    // Import has its own serial drain. It must not hold up a
                    // later scene event while copying a large movie.
                    appManager.imports.processSharedFiles(showResult: false)
                    appManager.cloud.becameActive()
                    appManager.refreshTelevisionEpisodes()
                case .enteredBackground:
                    // Every library change is saved when it is made, so there
                    // is nothing left to write here. Files still waiting for
                    // transcripts ask for time while the device charges.
                    Task { await TelevisionBackgroundWork.scheduleIfNeeded() }
                }
            }
        }
    }

    public func open(urls: [URL]) {
        let urls = urls.sorted { $0.absoluteString < $1.absoluteString }
        guard !urls.isEmpty else { return }
        eventContinuation?.yield(.openURLs(urls))
    }

    public func becameActive() {
        eventContinuation?.yield(.becameActive)
    }

    public func enteredBackground() {
        eventContinuation?.yield(.enteredBackground)
    }

    public func disconnect() {
        guard !isSigningOut else { return }
        appManager?.dismissFeaturePrompt()
        appManager?.stopPlayback()
        if appManager == nil {
            startupRequest = UUID()
            startupTask?.cancel()
            startupTask = nil
        }
    }
}

@MainActor
private struct StartupFailureView: View {
    let title: String
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(.title2)
            Text(message).multilineTextAlignment(.center)
            Button("Try Again", action: retry).buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
