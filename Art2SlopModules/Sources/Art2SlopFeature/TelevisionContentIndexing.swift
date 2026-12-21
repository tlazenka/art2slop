import Foundation
import os
import Art2SlopCore
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Mirrors the settled library into the core's store, then transcribes what
/// waits there and writes details from the transcripts. AppManager starts it
/// when a refresh settles; nothing in the app waits for it.
@MainActor
protocol TelevisionContentIndexing: AnyObject {
    /// `update` gets the status after the mirror and after each file;
    /// `detailsChanged` is called when the library's copy of details changed.
    func indexLibrary(
        update: @escaping @MainActor @Sendable (TelevisionTranscriptStatus) -> Void,
        detailsChanged: @escaping @MainActor @Sendable () -> Void
    ) async
}

/// The app's indexing: the library from the data manager's SwiftData store,
/// transcripts from on-device speech and details from those, in the shared
/// content store. The library copies the details for its screens and lists:
/// before the drain, after every few files and at the end.
@MainActor
final class DataManagerContentIndexing: TelevisionContentIndexing {
    /// Files described between copies of their details into the library.
    static let copyInterval = 5

    private let dataManager: DataManager
    private let service: TelevisionContentService
    private let authorize: @MainActor () async -> Bool
    private var describedSinceCopy = 0
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Content")

    /// `authorize` asks for speech recognition; tests answer it themselves.
    init(
        dataManager: DataManager,
        service: TelevisionContentService? = nil,
        authorize: @escaping @MainActor () async -> Bool = { await TelevisionSpeechTranscriber.requestAuthorization() }
    ) {
        self.dataManager = dataManager
        self.service = service ?? .shared
        self.authorize = authorize
    }

    func indexLibrary(
        update: @escaping @MainActor @Sendable (TelevisionTranscriptStatus) -> Void,
        detailsChanged: @escaping @MainActor @Sendable () -> Void
    ) async {
        guard let directory = dataManager.documentsDirectory, let queue = await service.queue() else { return }
        let content = queue.content
        do {
            let records = try await dataManager.library.contentRecords(in: directory)
            try await content.mirror(records)
            update(try await content.status())
        } catch {
            logger.error("The library could not be mirrored: \(String(describing: error), privacy: .private)")
            return
        }
        // Details a background task wrote while the app was away.
        await copyDetails(from: content, detailsChanged)
        // Ask once, from the foreground, only if a local transcription is needed.
        await queue.drain(authorize: authorize) { [weak self] outcome in
            if let status = try? await content.status() { await update(status) }
            if case .described = outcome { await self?.described(from: content, detailsChanged) }
        }
        if let status = try? await content.status() { update(status) }
        await copyDetails(from: content, detailsChanged)
        await TelevisionBackgroundWork.scheduleIfNeeded(content)
    }

    private func described(from content: TelevisionContentLibrary, _ detailsChanged: @MainActor @Sendable () -> Void) async {
        describedSinceCopy += 1
        guard describedSinceCopy >= Self.copyInterval else { return }
        await copyDetails(from: content, detailsChanged)
    }

    private func copyDetails(from content: TelevisionContentLibrary, _ detailsChanged: @MainActor @Sendable () -> Void) async {
        describedSinceCopy = 0
        do {
            let details = try await content.store.storedDetails()
            if try await dataManager.applyDerivedDetails(details) { detailsChanged() }
        } catch {
            logger.error("Details could not be copied into the library: \(String(describing: error), privacy: .private)")
        }
    }
}

/// Transcription in a background processing task, while the device charges.
/// It works only on files a foreground scan already mirrored, and only once
/// speech recognition has been allowed.
@MainActor
public enum TelevisionBackgroundWork {
    static let transcriptionIdentifier = "com.muttniks.art2slop.transcription"
    private static let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Background")

    /// Registers the background processing task. The app delegate calls this
    /// before launch finishes, as BGTaskScheduler requires.
    public static func register() {
        #if canImport(BackgroundTasks)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: transcriptionIdentifier, using: .main) { task in
            MainActor.assumeIsolated { run(task) }
        }
        if !registered { logger.error("The transcription task could not be registered.") }
        #endif
    }

    /// Asks for time while the device charges, if files wait for transcripts.
    static func scheduleIfNeeded(_ content: TelevisionContentLibrary) async {
        guard await content.hasPendingTranscriptions() else { return }
        schedule()
    }

    /// When the app goes to the background.
    static func scheduleIfNeeded(service: TelevisionContentService? = nil) async {
        guard let queue = await (service ?? .shared).queue() else { return }
        await scheduleIfNeeded(queue.content)
    }

    #if canImport(BackgroundTasks)
    private static func schedule() {
        let request = BGProcessingTaskRequest(identifier: transcriptionIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The simulator, or background work turned off for the app.
            logger.info("The transcription task was not scheduled: \(String(describing: error), privacy: .public)")
        }
    }

    private static func run(_ task: BGTask) {
        let work = Task { @MainActor in
            guard let queue = await TelevisionContentService.shared.queue() else {
                task.setTaskCompleted(success: false)
                return
            }
            await queue.drain()
            let finished = !Task.isCancelled
            if await queue.content.hasPendingTranscriptions() { schedule() }
            task.setTaskCompleted(success: finished)
        }
        task.expirationHandler = { work.cancel() }
    }
    #else
    private static func schedule() {}
    #endif
}
