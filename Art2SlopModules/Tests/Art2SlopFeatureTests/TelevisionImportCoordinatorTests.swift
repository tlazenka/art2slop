import Combine
import Foundation
import XCTest
@testable import Art2SlopFeature

final class TelevisionImportCoordinatorTests: XCTestCase {
    @MainActor
    func testProgressOnlyCoversTheCurrentBatchAndClearsBeforeAnEmptyInboxCheck() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 2)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let files = ["One.mp4", "Two.m4a"].map { URL(fileURLWithPath: "/import-fixtures/" + $0) }
        let work = coordinator.importFiles(files)
        coordinator.processSharedFiles(showResult: false)
        guard await waitUntil({ coordinator.progress == .init(current: 1, total: 2) }) else { return }
        XCTAssertTrue(importer.complete(at: 0, with: TelevisionImportReport(imported: ["One.mp4", "Two.m4a"])))
        guard await waitUntil({ importer.operations.count == 2 }) else { return }
        XCTAssertTrue(coordinator.isImporting)
        XCTAssertNil(coordinator.progress)
        XCTAssertTrue(importer.complete(at: 1, with: TelevisionImportReport()))
        await work.value
        XCTAssertNil(coordinator.progress)
        XCTAssertFalse(coordinator.isImporting)
    }

    @MainActor
    func testCancellationBeforePublicationDoesNotPresentAnEmptyResult() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 1)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let work = coordinator.importFiles([URL(fileURLWithPath: "/import-fixtures/Show-S01E01.mp4")])
        guard await waitUntil({ coordinator.progress == .init(current: 1, total: 1) }) else { return }
        work.cancel()
        XCTAssertTrue(importer.complete(at: 0, with: TelevisionImportReport()))
        await work.value

        XCTAssertNil(coordinator.report)
        XCTAssertNil(coordinator.progress)
        XCTAssertEqual(coordinator.libraryRevision, 0)
        XCTAssertFalse(coordinator.isImporting)
    }

    @MainActor
    func testCancellationRetainsCompletedResultsDropsQueuedArrivalsAndAllowsANewBatch() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 2)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let first = URL(fileURLWithPath: "/import-fixtures/Show-S01E01.mp4")
        let canceled = URL(fileURLWithPath: "/import-fixtures/Show-S01E02.mp4")
        let later = URL(fileURLWithPath: "/import-fixtures/Show-S01E03.mp4")
        let work = coordinator.importFiles([first])
        guard await waitUntil({ importer.operations.count == 1 }) else { return }
        coordinator.importFiles([canceled])
        work.cancel()
        XCTAssertTrue(importer.complete(at: 0, with: TelevisionImportReport(imported: ["first"])))
        await work.value

        XCTAssertEqual(importer.operations, [.files([first])])
        XCTAssertEqual(coordinator.report?.imported, ["first"])
        XCTAssertEqual(coordinator.libraryRevision, 1)
        XCTAssertFalse(coordinator.isImporting)

        let newWork = coordinator.importFiles([later])
        guard await waitUntil({ importer.operations.count == 2 }) else { return }
        XCTAssertTrue(importer.complete(at: 1, with: TelevisionImportReport(imported: ["later"])))
        await newWork.value
        XCTAssertEqual(importer.operations, [.files([first]), .files([later])])
        XCTAssertEqual(importer.maximumConcurrentOperations, 1)
        XCTAssertEqual(coordinator.report?.imported, ["later"])
        XCTAssertEqual(coordinator.libraryRevision, 2)
        XCTAssertFalse(coordinator.isImporting)
    }

    @MainActor
    func testQueuedURLBatchesRemainSerialAndAggregatePartialResults() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 3)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let firstStarted = expectation(description: "First batch started")
        let secondStarted = expectation(description: "Second batch started")
        let thirdStarted = expectation(description: "Third batch started")
        importer.onStarted = { index, _ in
            switch index {
            case 0: firstStarted.fulfill()
            case 1: secondStarted.fulfill()
            case 2: thirdStarted.fulfill()
            default: break
            }
        }
        let first = URL(fileURLWithPath: "/import-fixtures/Show-S01E01.mp4")
        let second = URL(fileURLWithPath: "/import-fixtures/Show-S01E02.mp4")
        let third = URL(fileURLWithPath: "/import-fixtures/Show-S01E03.mp4")

        let firstWork = coordinator.importFiles([first])
        await fulfillment(of: [firstStarted], timeout: 2)
        let secondWork = coordinator.importFiles([second])
        let thirdWork = coordinator.importFiles([third])
        XCTAssertEqual(importer.operations, [.files([first])])
        XCTAssertTrue(coordinator.isImporting)

        guard importer.complete(at: 0, with: TelevisionImportReport(
            imported: ["Show-S01E01.mp4"], failures: ["A second selected file was invalid"]
        )) else { return XCTFail("First batch never started") }
        await fulfillment(of: [secondStarted], timeout: 2)
        XCTAssertEqual(importer.operations, [.files([first]), .files([second])])
        guard importer.complete(at: 1, with: TelevisionImportReport(
            skipped: ["Show-S01E02.mp4"]
        )) else { return XCTFail("Queued second batch was dropped") }
        await fulfillment(of: [thirdStarted], timeout: 2)
        XCTAssertTrue(coordinator.isImporting, "The shared task covers every queued batch")
        guard importer.complete(at: 2, with: TelevisionImportReport(
            failures: ["Show-S01E03.mp4 could not be copied"]
        )) else { return XCTFail("Queued third batch was dropped") }

        await firstWork.value
        await secondWork.value
        await thirdWork.value
        XCTAssertEqual(importer.operations, [.files([first]), .files([second]), .files([third])])
        XCTAssertEqual(importer.maximumConcurrentOperations, 1)
        XCTAssertFalse(coordinator.isImporting)
        XCTAssertEqual(coordinator.report?.imported, ["Show-S01E01.mp4"])
        XCTAssertEqual(coordinator.report?.skipped, ["Show-S01E02.mp4"])
        XCTAssertEqual(coordinator.report?.failures, [
            "A second selected file was invalid", "Show-S01E03.mp4 could not be copied"
        ])
        XCTAssertEqual(coordinator.libraryRevision, 2, "Imported and existing files refresh the library; failure-only batches do not")
    }

    @MainActor
    func testSharedRequestsCoalesceButAnArrivalDuringDrainGetsOneFollowUp() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 3)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let fileStarted = expectation(description: "File batch started")
        let sharedStarted = expectation(description: "First shared pass started")
        let followUpStarted = expectation(description: "Follow-up shared pass started")
        importer.onStarted = { index, _ in
            switch index {
            case 0: fileStarted.fulfill()
            case 1: sharedStarted.fulfill()
            case 2: followUpStarted.fulfill()
            default: break
            }
        }
        let file = URL(fileURLWithPath: "/import-fixtures/Show-S01E01.mp4")
        let work = coordinator.importFiles([file])
        await fulfillment(of: [fileStarted], timeout: 2)

        coordinator.processSharedFiles(showResult: false)
        coordinator.processSharedFiles(showResult: false)
        coordinator.processSharedFiles(showResult: true)
        XCTAssertEqual(importer.operations, [.files([file])])
        guard importer.complete(at: 0, with: TelevisionImportReport(imported: ["first"])) else {
            return XCTFail("File batch never started")
        }
        await fulfillment(of: [sharedStarted], timeout: 2)

        // These arrivals occur after the first shared pass has taken its snapshot.
        // They require one later pass, while duplicates of that pending pass coalesce.
        coordinator.processSharedFiles(showResult: false)
        coordinator.processSharedFiles(showResult: true)
        let lastWork = coordinator.processSharedFiles(showResult: false)
        XCTAssertEqual(importer.operations, [.files([file]), .shared])
        guard importer.complete(at: 1, with: TelevisionImportReport(imported: ["shared-first"])) else {
            return XCTFail("Queued shared pass was dropped")
        }
        await fulfillment(of: [followUpStarted], timeout: 2)
        guard importer.complete(at: 2, with: TelevisionImportReport(imported: ["shared-later"])) else {
            return XCTFail("Share arriving during the drain was dropped")
        }

        await work.value
        await lastWork.value
        XCTAssertEqual(importer.operations, [.files([file]), .shared, .shared])
        XCTAssertEqual(importer.maximumConcurrentOperations, 1)
        XCTAssertEqual(coordinator.report?.imported, ["first", "shared-first", "shared-later"])
        XCTAssertFalse(coordinator.isImporting)
    }

    @MainActor
    func testAutomaticEmptyPassKeepsPriorReportWhileExplicitEmptyPassReplacesIt() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 2)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let automaticStarted = expectation(description: "Automatic pass started")
        let explicitStarted = expectation(description: "Explicit pass started")
        importer.onStarted = { index, _ in
            if index == 0 { automaticStarted.fulfill() }
            if index == 1 { explicitStarted.fulfill() }
        }
        let priorError = NSError(domain: "ImportCoordinatorTests", code: 1,
                                 userInfo: [NSLocalizedDescriptionKey: "A selected file was unavailable"])
        coordinator.reportSelectionError(priorError)

        let automatic = coordinator.processSharedFiles(showResult: false)
        await fulfillment(of: [automaticStarted], timeout: 2)
        guard importer.complete(at: 0, with: TelevisionImportReport()) else {
            return XCTFail("Automatic pass never started")
        }
        await automatic.value
        XCTAssertEqual(coordinator.report?.failures, [priorError.localizedDescription])

        let explicit = coordinator.processSharedFiles()
        await fulfillment(of: [explicitStarted], timeout: 2)
        guard importer.complete(at: 1, with: TelevisionImportReport()) else {
            return XCTFail("Explicit pass never started")
        }
        await explicit.value
        XCTAssertNotNil(coordinator.report)
        XCTAssertFalse(coordinator.report?.hasResults ?? true)
        XCTAssertEqual(coordinator.libraryRevision, 0)
    }

    @MainActor
    func testPickerCancellationDoesNotCreateOrReplaceAReport() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 0)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)

        coordinator.reportSelectionError(cancelled)
        XCTAssertNil(coordinator.report)
        let failure = NSError(domain: "ImportCoordinatorTests", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "The provider could not read the selected file"])
        coordinator.reportSelectionError(failure)
        coordinator.reportSelectionError(cancelled)
        XCTAssertEqual(coordinator.report?.failures, [failure.localizedDescription])
        XCTAssertFalse(coordinator.isImporting)
        XCTAssertTrue(importer.operations.isEmpty)
    }

    @MainActor
    func testBusyPublicationCanQueueAnArrivalWithoutStartingAnotherDrain() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 2)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let firstStarted = expectation(description: "Original batch started")
        let secondStarted = expectation(description: "Reentrant batch started")
        importer.onStarted = { index, _ in
            if index == 0 { firstStarted.fulfill() }
            if index == 1 { secondStarted.fulfill() }
        }
        let first = URL(fileURLWithPath: "/import-fixtures/Show-S01E01.mp4")
        let second = URL(fileURLWithPath: "/import-fixtures/Show-S01E02.mp4")
        var queued = false
        var reentrantWork: Task<Void, Never>?
        let observation = coordinator.$isImporting.dropFirst().sink { busy in
            MainActor.assumeIsolated {
                if busy, !queued {
                    queued = true
                    reentrantWork = coordinator.importFiles([second])
                }
            }
        }
        defer { observation.cancel() }

        let originalWork = coordinator.importFiles([first])
        await fulfillment(of: [firstStarted], timeout: 2)
        XCTAssertEqual(importer.operations, [.files([first])])
        guard importer.complete(at: 0, with: TelevisionImportReport(imported: ["first"])) else {
            return XCTFail("Original batch never started")
        }
        await fulfillment(of: [secondStarted], timeout: 2)
        guard importer.complete(at: 1, with: TelevisionImportReport(imported: ["second"])) else {
            return XCTFail("Reentrant arrival was dropped")
        }
        await originalWork.value
        await reentrantWork?.value

        XCTAssertEqual(importer.maximumConcurrentOperations, 1)
        XCTAssertEqual(coordinator.report?.imported, ["first", "second"])
        XCTAssertFalse(coordinator.isImporting)
    }

    @MainActor
    func testIdlePublicationCanQueueAnArrivalBeforeTheSharedTaskFinishes() async {
        let importer = ControlledTelevisionImporter(expectedOperationCount: 2)
        defer { importer.finishPendingWork() }
        let coordinator = TelevisionImportCoordinator(importer: importer)
        let firstStarted = expectation(description: "Original batch started")
        let followUpStarted = expectation(description: "Idle-transition batch started")
        importer.onStarted = { index, _ in
            if index == 0 { firstStarted.fulfill() }
            if index == 1 { followUpStarted.fulfill() }
        }
        let first = URL(fileURLWithPath: "/import-fixtures/Show-S01E01.mp4")
        let second = URL(fileURLWithPath: "/import-fixtures/Show-S01E02.mp4")
        var queued = false
        var reentrantWork: Task<Void, Never>?
        let observation = coordinator.$isImporting.dropFirst().sink { busy in
            MainActor.assumeIsolated {
                if !busy, !queued {
                    queued = true
                    reentrantWork = coordinator.importFiles([second])
                }
            }
        }
        defer { observation.cancel() }

        let originalWork = coordinator.importFiles([first])
        await fulfillment(of: [firstStarted], timeout: 2)
        guard importer.complete(at: 0, with: TelevisionImportReport(imported: ["first"])) else {
            return XCTFail("Original batch never started")
        }
        await fulfillment(of: [followUpStarted], timeout: 2)
        XCTAssertTrue(coordinator.isImporting, "An idle publication must not overwrite the busy state of a new arrival")
        guard importer.complete(at: 1, with: TelevisionImportReport(imported: ["second"])) else {
            return XCTFail("Arrival during idle publication was dropped")
        }
        await originalWork.value
        await reentrantWork?.value

        XCTAssertEqual(importer.operations, [.files([first]), .files([second])])
        XCTAssertEqual(importer.maximumConcurrentOperations, 1)
        XCTAssertEqual(coordinator.report?.imported, ["first", "second"])
        XCTAssertFalse(coordinator.isImporting)
    }
}

/// Explicit completions keep the importer suspended so tests can deliver arrivals
/// during an operation without using real files, provider sessions, or App Groups.
@MainActor
private final class ControlledTelevisionImporter: TelevisionImporting {
    enum Operation: Equatable {
        case files([URL])
        case shared
    }

    private struct Call {
        let operation: Operation
        var completion: CheckedContinuation<TelevisionImportReport, Never>?
    }

    private var calls: [Call] = []
    private let expectedOperationCount: Int
    private var finishing = false
    private var activeOperations = 0
    private(set) var maximumConcurrentOperations = 0
    var onStarted: (@MainActor (Int, Operation) -> Void)?
    var operations: [Operation] { calls.map(\.operation) }

    init(expectedOperationCount: Int) { self.expectedOperationCount = expectedOperationCount }

    func importFiles(_ urls: [URL], progress: TelevisionImportProgress.Update) async -> TelevisionImportReport {
        progress(.init(current: 1, total: urls.count))
        return await perform(.files(urls))
    }

    func processSharedFiles(progress: TelevisionImportProgress.Update) async -> TelevisionImportReport {
        await perform(.shared)
    }

    @discardableResult
    func complete(at index: Int, with report: TelevisionImportReport) -> Bool {
        guard calls.indices.contains(index), let completion = calls[index].completion else { return false }
        calls[index].completion = nil
        completion.resume(returning: report)
        return true
    }

    func finishPendingWork() {
        finishing = true
        onStarted = nil
        for index in calls.indices { _ = complete(at: index, with: TelevisionImportReport()) }
    }

    private func perform(_ operation: Operation) async -> TelevisionImportReport {
        guard !finishing else { return TelevisionImportReport() }
        activeOperations += 1
        maximumConcurrentOperations = max(maximumConcurrentOperations, activeOperations)
        let report = await withCheckedContinuation { (continuation: CheckedContinuation<TelevisionImportReport, Never>) in
            let index = calls.count
            calls.append(Call(operation: operation, completion: continuation))
            if index < expectedOperationCount {
                onStarted?(index, operation)
            } else {
                // Fail promptly instead of leaving the shared task suspended
                // forever if a regression produces an unexpected extra pass.
                XCTFail("Unexpected importer operation \(index + 1)")
                _ = complete(at: index, with: TelevisionImportReport())
            }
        }
        activeOperations -= 1
        return report
    }
}
