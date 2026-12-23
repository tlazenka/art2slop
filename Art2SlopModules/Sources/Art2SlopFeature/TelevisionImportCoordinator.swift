import Combine
import Foundation

/// A single UI owner queues all arrivals. The importer performs file I/O on its actor.
@MainActor
final class TelevisionImportCoordinator: ObservableObject {
    @Published private(set) var isImporting = false
    @Published private(set) var progress: TelevisionImportProgress?
    @Published private(set) var report: TelevisionImportReport?
    @Published private(set) var libraryRevision: UInt64 = 0

    private enum Request {
        case files([URL])
        case shared
    }

    private let importer: any TelevisionImporting
    private var requests: [Request] = []
    private var sharedRequestQueued = false
    private var showSharedResult = false
    private var work: Task<Void, Never>?

    init(importer: any TelevisionImporting) { self.importer = importer }

    @discardableResult
    func importFiles(_ urls: [URL]) -> Task<Void, Never> {
        if !urls.isEmpty { requests.append(.files(urls)) }
        return startWork()
    }

    @discardableResult
    func processSharedFiles(showResult: Bool = true) -> Task<Void, Never> {
        showSharedResult = showSharedResult || showResult
        if !sharedRequestQueued {
            requests.append(.shared)
            sharedRequestQueued = true
        }
        return startWork()
    }

    func reportSelectionError(_ error: Error) {
        let failure = error as NSError
        guard failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError else { return }
        report = TelevisionImportReport(failures: [error.localizedDescription])
    }

    func dismissReport() { report = nil }

    func finishPendingImports() async { await work?.value }

    private func startWork() -> Task<Void, Never> {
        if let work { return work }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.drain()
        }
        work = task
        // @Published delivers synchronously. Store the owner before a busy-state
        // subscriber can enqueue more work and accidentally start another drain.
        isImporting = true
        return task
    }

    private func drain() async {
        var combined = TelevisionImportReport()
        while true {
            if Task.isCancelled {
                // A batch already published by the importer is reported below;
                // cancellation only drops arrivals that have not begun copying.
                requests.removeAll()
                sharedRequestQueued = false
                showSharedResult = false
                work = nil
                isImporting = false
                return
            }
            if requests.isEmpty {
                // Keep ownership while publishing idle. A synchronous observer
                // may enqueue more work; this task must consume it before exiting.
                isImporting = false
                guard !requests.isEmpty else {
                    work = nil
                    return
                }
                isImporting = true
            }
            let request = requests.removeFirst()
            // File copies stay synchronous on the importer actor. Keep only the
            // latest position if a batch advances faster than the UI.
            let (updates, sender) = AsyncStream<TelevisionImportProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let observe = Task {
                for await position in updates { progress = position }
            }
            let update: TelevisionImportProgress.Update = { sender.yield($0) }
            let result: TelevisionImportReport
            let shouldShowEmpty: Bool
            switch request {
            case let .files(urls):
                shouldShowEmpty = true
                result = await importer.importFiles(urls, progress: update)
            case .shared:
                // Requests arriving during this await may queue one follow-up
                // pass, so a newly published share is not lost to coalescing.
                sharedRequestQueued = false
                shouldShowEmpty = showSharedResult
                showSharedResult = false
                result = await importer.processSharedFiles(progress: update)
            }
            sender.finish()
            await observe.value
            progress = nil
            combined.imported += result.imported
            combined.skipped += result.skipped
            combined.failures += result.failures
            if result.hasResults || (shouldShowEmpty && !Task.isCancelled) { report = combined }
            if !result.imported.isEmpty || !result.skipped.isEmpty { libraryRevision &+= 1 }
        }
    }
}
