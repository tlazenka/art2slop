import Foundation
import os
import Art2SlopCore
#if canImport(UIKit)
import UIKit
#endif

/// Art2SlopCore's store as the app uses it: the files in Documents as
/// media_item rows, and what is made from them on the device, starting with
/// their transcripts. The SwiftData library stays the app's object graph, and
/// the app's own events stay in LocalAnalytics; each scan that settles mirrors
/// the library here. Only the events the core's workflows declare, such as
/// transcript_ready, are written to this store, with each transition.
final class TelevisionContentLibrary: Sendable {
    let store: TelevisionStore
    /// Where the files are: relative paths in the store are below it.
    let documentsDirectory: URL
    /// The GA4 device fields the core stamps on its workflows' events.
    let device: AnalyticsDevice

    init(store: TelevisionStore, documentsDirectory: URL, device: AnalyticsDevice) {
        self.store = store
        self.documentsDirectory = documentsDirectory
        self.device = device
    }

    /// Opens or creates the store at `url`, with its offline installation.
    static func open(at url: URL, documentsDirectory: URL, device: AnalyticsDevice) async throws -> TelevisionContentLibrary {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = try TelevisionStore(path: url.path)
        try await store.bootstrap(device: device)
        return TelevisionContentLibrary(store: store, documentsDirectory: documentsDirectory, device: device)
    }

    /// Mirrors one complete scan of the library.
    func mirror(_ records: [MediaRecord]) async throws {
        try await store.reconcileLibrary(records)
    }

    func status() async throws -> TelevisionTranscriptStatus {
        TelevisionTranscriptStatus(try await store.transcriptionProgress())
    }

    func hasPendingTranscriptions() async -> Bool {
        (try? await store.pendingTranscriptions(limit: 1).isEmpty == false) ?? false
    }

    func fileURL(for item: PendingTranscription) -> URL {
        documentsDirectory.appendingPathComponent(item.relativePath)
    }
}

/// How far transcription has got across the playable library, for Settings.
struct TelevisionTranscriptStatus: Equatable, Sendable {
    var transcribed: Int
    var waiting: Int
    var failed: Int
    /// No audio, no speech, or a language this device does not recognize.
    var skipped: Int

    init(transcribed: Int = 0, waiting: Int = 0, failed: Int = 0, skipped: Int = 0) {
        self.transcribed = transcribed
        self.waiting = waiting
        self.failed = failed
        self.skipped = skipped
    }

    init(_ progress: TranscriptionProgress) {
        self.init(transcribed: progress.transcribed, waiting: progress.waiting,
                  failed: progress.failed, skipped: progress.skipped)
    }

    var total: Int { transcribed + waiting + failed + skipped }
}

/// The process's one content store and transcription queue, shared by the
/// app and the background processing task, so their work never overlaps.
/// It opens on first use.
@MainActor
final class TelevisionContentService {
    private(set) static var shared = TelevisionContentService()

    /// A background task may run before the scene has finished a pending reset.
    nonisolated static var defaultStoreURL: URL? {
        guard let storage = try? TelevisionUserStorage(), !storage.isSigningOut else { return nil }
        return storage.directory.appendingPathComponent("TelevisionCore.sqlite")
    }

    private var storeURL: URL?
    private let documentsDirectory: URL?
    private let transcriber: any TelevisionTranscribing
    private let describer: any TelevisionDetailsWriting
    private var cloud: (any CloudMediaSyncing)?
    private lazy var exchange = CloudMediaExchange { [weak self] in self?.cloud }
    private var opening: Task<TelevisionTranscriptionQueue?, Never>?
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Content")

    init(
        storeURL: URL? = TelevisionContentService.defaultStoreURL,
        documentsDirectory: URL? = FileManager.default.documentDirectoryUrl,
        transcriber: any TelevisionTranscribing = TelevisionSpeechTranscriber(),
        describer: any TelevisionDetailsWriting = TelevisionDetailsWriter()
    ) {
        self.storeURL = storeURL
        self.documentsDirectory = documentsDirectory
        self.transcriber = transcriber
        self.describer = describer
    }

    /// The process-wide queue can open before the foreground scene does.
    /// The exchange reads this reference again on every operation.
    func configureCloud(_ cloud: any CloudMediaSyncing) {
        self.cloud = cloud
    }

    func stopForSignOut() async {
        storeURL = nil
        cloud = nil
        let queue = await opening?.value
        await queue?.stopForSignOut()
        opening = nil
    }

    static func startFreshSession() {
        shared = TelevisionContentService()
    }

    func uploadLibrary() async throws {
        guard let queue = await queue() else { return }
        try await exchange.upload(queue.content, reconnect: true)
    }

    /// The queue over the opened store; nil when the store cannot open, which
    /// never stops playback.
    func queue() async -> TelevisionTranscriptionQueue? {
        guard let storeURL else { return nil }
        if let opening { return await opening.value }
        guard let documentsDirectory else { return nil }
        let (transcriber, describer, logger) = (transcriber, describer, logger)
        let exchange = self.exchange
        let device = AnalyticsDevice.current()
        let task = Task<TelevisionTranscriptionQueue?, Never> {
            do {
                let content = try await TelevisionContentLibrary.open(
                    at: storeURL, documentsDirectory: documentsDirectory, device: device
                )
                return TelevisionTranscriptionQueue(
                    content: content, transcriber: transcriber, describer: describer, exchange: exchange
                )
            } catch {
                logger.error("The content store could not open: \(String(describing: error), privacy: .private)")
                return nil
            }
        }
        opening = task
        return await task.value
    }
}

extension AnalyticsDevice {
    /// This device and app, as the core's events record them.
    @MainActor
    static func current(bundle: Bundle = .main) -> AnalyticsDevice {
        #if canImport(UIKit)
        let device = UIDevice.current
        let category: String
        switch device.userInterfaceIdiom {
        case .pad: category = "tablet"
        case .mac: category = "desktop"
        default: category = "mobile"
        }
        let system = device.systemName
        let version = device.systemVersion
        #else
        let category = "desktop"
        let system = "macOS"
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        #endif
        let appVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return AnalyticsDevice(
            timeZoneOffsetSeconds: TimeZone.current.secondsFromGMT(),
            appID: bundle.bundleIdentifier ?? "com.muttniks.art2slop",
            appVersion: String((appVersion?.isEmpty == false ? appVersion! : "1.0").prefix(64)),
            category: category,
            operatingSystem: String((system.isEmpty ? "iOS" : system).prefix(64)),
            operatingSystemVersion: String((version.isEmpty ? "0" : version).prefix(64)),
            language: Locale.preferredLanguages.first.map { String($0.lowercased().prefix(35)) }
        )
    }
}
