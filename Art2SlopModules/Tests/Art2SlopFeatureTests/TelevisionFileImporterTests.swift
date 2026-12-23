import Foundation
import ShareInbox
import XCTest
@testable import Art2SlopFeature

final class TelevisionFileImporterTests: XCTestCase {
    func testDirectImportPreservesOriginalBytesAndTheEntireFilename() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        // Direct file import does not apply the shared inbox's filename limit.
        let filename = String(repeating: "Long Series ", count: 12) + "- S01E02.mp4"
        let bytes = Data("original movie bytes".utf8)
        let source = try fixture.source(filename, bytes: bytes)

        let report = await fixture.importer.importFiles([source])

        XCTAssertEqual(report.imported, [filename])
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), bytes, "Import must leave the provider's original intact")
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent(filename)), bytes)
        XCTAssertEqual(try fixture.publishedNames(), [filename])
        XCTAssertTrue(try fixture.stagingIsEmpty())
    }

    func testSharedImportUsesManifestFilenameAndAcknowledgesOnlyAfterPublication() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let bytes = Data("queued movie bytes".utf8)
        let original = try fixture.source("provider-temporary-file.mov", bytes: bytes)
        let filename = "Queued Show - S02E03.mov"
        try fixture.inbox.stage(file: original, filename: filename, typeIdentifier: "com.apple.quicktime-movie")
        let queued = try XCTUnwrap(try fixture.pendingJobs().first)
        XCTAssertEqual(queued.file.lastPathComponent, "payload")
        XCTAssertEqual(queued.filename, filename)

        let report = await fixture.importer.processSharedFiles()

        XCTAssertEqual(report.imported, [filename])
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent(filename)), bytes)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertTrue(try fixture.pendingJobs().isEmpty)
        let repeated = await fixture.importer.processSharedFiles()
        XCTAssertFalse(repeated.hasResults)
    }

    func testExistingDestinationIsKeptWithoutOverwritingOrRenaming() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let filename = "Existing Show - S01E01.mp4"
        let kept = Data("existing library movie".utf8)
        let replacement = Data("different incoming movie".utf8)
        let destination = fixture.documents.appendingPathComponent(filename)
        try kept.write(to: destination)
        let source = try fixture.source(filename, bytes: replacement)

        let report = await fixture.importer.importFiles([source])

        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertEqual(report.skipped.count, 1)
        XCTAssertTrue(report.message.contains("existing files kept"))
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: destination), kept)
        XCTAssertEqual(try Data(contentsOf: source), replacement)
        XCTAssertEqual(try fixture.publishedNames(), [filename])
    }

    func testLogicalDuplicateMatchesLegacyCaseAndDiacriticInsensitiveIdentity() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let existing = "Café Show - S01E02.mp4"
        let incoming = "CAFE SHOW - s1e2 alternative.mov"
        let kept = Data("keep this episode".utf8)
        try kept.write(to: fixture.documents.appendingPathComponent(existing))
        let source = try fixture.source(incoming)

        let report = await fixture.importer.importFiles([source])

        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertEqual(report.skipped.count, 1)
        XCTAssertTrue(report.skipped[0].contains(existing))
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.documents.appendingPathComponent(incoming).path))
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent(existing)), kept)
        XCTAssertEqual(try fixture.publishedNames(), [existing])
    }

    func testSequentialImportsAndAnAlreadyOwnedURLDoNotCreateCopies() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let filename = "Repeat Show - S01E01.m4v"
        let source = try fixture.source(filename)

        let first = await fixture.importer.importFiles([source])
        let second = await fixture.importer.importFiles([source])
        let owned = await fixture.importer.importFiles([fixture.documents.appendingPathComponent(filename)])

        XCTAssertEqual(first.imported, [filename])
        XCTAssertEqual(second.skipped.count, 1)
        XCTAssertEqual(owned.skipped.count, 1)
        XCTAssertTrue(second.failures.isEmpty)
        XCTAssertTrue(owned.failures.isEmpty)
        XCTAssertEqual(try fixture.publishedNames(), [filename])
        XCTAssertTrue(try fixture.stagingIsEmpty())
    }

    func testInvalidNamesAndNonmediaAreReportedWithoutPreventingValidBatchItems() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let invalidNames = [" - S01E02.mp4", "Notes - S01E03.txt", "Notes.txt"]
        let invalid = try invalidNames.map { try fixture.source($0) }
        let validNames = ["Valid Show - S01E04.mp4", "Holiday.mp4"]
        let valid = try validNames.map { try fixture.source($0) }

        let (updates, sender) = AsyncStream<TelevisionImportProgress>.makeStream()
        let report = await fixture.importer.importFiles(invalid + valid) { sender.yield($0) }
        sender.finish()
        let progress = await updates.reduce(into: [TelevisionImportProgress]()) { $0.append($1) }
        XCTAssertEqual(progress, (1...5).map { .init(current: $0, total: 5) })

        XCTAssertEqual(report.imported, validNames)
        XCTAssertEqual(report.failures.count, 3)
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(report.message.contains("Example Show - S01E02.mp4"))
        XCTAssertTrue(report.message.contains("Only video and audio files can be imported"))
        for name in invalidNames {
            XCTAssertTrue(report.failures.contains { $0.contains(name) })
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.documents.appendingPathComponent(name).path))
        }
        XCTAssertEqual(try fixture.publishedNames(), validNames.sorted())
        XCTAssertTrue((invalid + valid).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testPlainVideoAndAudioKeepTheirNamesAndBytes() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let video = try fixture.source("Holiday.mov", bytes: Data("holiday video".utf8))
        let audio = try fixture.source("Bedtime Story.m4a", bytes: Data("bedtime audio".utf8))

        let report = await fixture.importer.importFiles([video, audio])

        XCTAssertEqual(report.imported, ["Holiday.mov", "Bedtime Story.m4a"])
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("Holiday.mov")), Data("holiday video".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("Bedtime Story.m4a")), Data("bedtime audio".utf8))
        XCTAssertEqual(try fixture.publishedNames(), ["Bedtime Story.m4a", "Holiday.mov"])
        XCTAssertTrue(try fixture.stagingIsEmpty())
    }

    func testADifferentFileWithATakenNameGetsTheNextNumberedName() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let kept = Data("the first clip".utf8)
        try kept.write(to: fixture.documents.appendingPathComponent("Clip.mov"))
        let second = try fixture.source("Clip.mov", bytes: Data("another clip".utf8))

        let first = await fixture.importer.importFiles([second])
        XCTAssertEqual(first.imported, ["Clip 2.mov"])
        XCTAssertTrue(first.failures.isEmpty)

        let third = try fixture.source("Clip.mov", bytes: Data("a third clip".utf8))
        let next = await fixture.importer.importFiles([third])
        XCTAssertEqual(next.imported, ["Clip 3.mov"])

        XCTAssertEqual(try fixture.publishedNames(), ["Clip 2.mov", "Clip 3.mov", "Clip.mov"])
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("Clip.mov")), kept)
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("Clip 2.mov")), Data("another clip".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("Clip 3.mov")), Data("a third clip".utf8))
    }

    func testTheSameFileImportedAgainIsSkippedUnderAnyOfItsNames() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        try Data("first".utf8).write(to: fixture.documents.appendingPathComponent("Clip.mov"))
        try Data("second".utf8).write(to: fixture.documents.appendingPathComponent("Clip 2.mov"))
        let again = try fixture.source("Clip.mov", bytes: Data("second".utf8))
        let original = fixture.documents.appendingPathComponent("Clip.mov")

        let report = await fixture.importer.importFiles([again, original])

        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.skipped, ["Clip.mov: already in the library as Clip 2.mov.", "Clip.mov: already in the library."])
        XCTAssertEqual(try fixture.publishedNames(), ["Clip 2.mov", "Clip.mov"])
        XCTAssertTrue(try fixture.stagingIsEmpty())
    }

    func testAPlainFileAddedByFinderDuringCopyMovesTheImportToTheNextName() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let source = try fixture.source("Rain.m4a", bytes: Data("incoming rain".utf8))
        let finderCopy = fixture.documents.appendingPathComponent("Rain.m4a")
        let finderBytes = Data("Finder's rain".utf8)
        let inbox = fixture.inbox
        let importer = TelevisionFileImporter(documentsDirectory: fixture.documents, inboxProvider: { inbox }) { source, staged in
            try FileManager.default.copyItem(at: source, to: staged)
            try finderBytes.write(to: finderCopy)
        }

        let report = await importer.importFiles([source])

        XCTAssertEqual(report.imported, ["Rain 2.m4a"])
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: finderCopy), finderBytes)
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("Rain 2.m4a")), Data("incoming rain".utf8))
        XCTAssertTrue(try fixture.stagingIsEmpty())
    }

    func testAFolderWithTheFilesNameIsKeptAndTheImportUsesTheNextName() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        try FileManager.default.createDirectory(
            at: fixture.documents.appendingPathComponent("Clip.mov", isDirectory: true), withIntermediateDirectories: false
        )
        let source = try fixture.source("Clip.mov")

        let report = await fixture.importer.importFiles([source])

        XCTAssertEqual(report.imported, ["Clip 2.mov"])
        XCTAssertTrue(report.failures.isEmpty)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.documents.appendingPathComponent("Clip.mov").path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testDirectoriesAndSymbolicLinksAreNeitherImportedNorListedAsMovies() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let folder = fixture.sources.appendingPathComponent("Folder Show - S01E01.mp4", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = fixture.root.appendingPathComponent("Real Show - S01E02.mov")
        let bytes = Data("real movie file".utf8)
        try bytes.write(to: target)
        let link = fixture.sources.appendingPathComponent("Link Show - S01E02.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let report = await fixture.importer.importFiles([folder, link])

        XCTAssertEqual(report.failures.count, 2)
        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(try fixture.publishedNames().isEmpty)
        XCTAssertEqual(FileManager.default.allVideos(at: fixture.sources), [])
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertTrue(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    func testFailedCopyCleansPartialStagingAndPublishesNothing() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let bytes = Data("complete source".utf8)
        let source = try fixture.source("Failure Show - S01E01.mp4", bytes: bytes)
        let inbox = fixture.inbox
        let failing = TelevisionFileImporter(documentsDirectory: fixture.documents, inboxProvider: { inbox }) { _, destination in
            try Data("partial".utf8).write(to: destination)
            throw SimulatedCopyFailure()
        }

        let report = await failing.importFiles([source])

        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(try fixture.publishedNames().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.documents.appendingPathComponent(source.lastPathComponent).path))
        XCTAssertTrue(try fixture.stagingIsEmpty())
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testCancellationAfterCopyDiscardsStagingAndStopsTheRemainingBatch() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let first = try fixture.source("Canceled Show - S01E01.mp4")
        let second = try fixture.source("Canceled Show - S01E02.mp4")
        let inbox = fixture.inbox
        let importer = TelevisionFileImporter(documentsDirectory: fixture.documents, inboxProvider: { inbox }) { source, staged in
            try FileManager.default.copyItem(at: source, to: staged)
            // Cancel this child task at the exact publication boundary, without
            // a timing sleep or canceling the XCTest task itself.
            withUnsafeCurrentTask { $0?.cancel() }
        }

        let operation = Task { await importer.importFiles([first, second]) }
        let report = await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertFalse(report.hasResults, "Cancellation is not an import failure alert")
        XCTAssertTrue(try fixture.publishedNames().isEmpty)
        XCTAssertTrue(try fixture.stagingIsEmpty())
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testCanceledSharedCopyRetainsItsJobForAnotherDrain() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let filename = "Canceled Share - S01E01.mp4"
        let source = try fixture.source(filename)
        try fixture.inbox.stage(file: source, filename: filename, typeIdentifier: "public.mpeg-4")
        let inbox = fixture.inbox
        let importer = TelevisionFileImporter(documentsDirectory: fixture.documents, inboxProvider: { inbox }) { source, staged in
            try FileManager.default.copyItem(at: source, to: staged)
            withUnsafeCurrentTask { $0?.cancel() }
        }

        let operation = Task { await importer.processSharedFiles() }
        let report = await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertFalse(report.hasResults)
        XCTAssertTrue(try fixture.publishedNames().isEmpty)
        XCTAssertTrue(try fixture.stagingIsEmpty())
        XCTAssertEqual(try fixture.pendingJobs().map(\.filename), [filename])
        let retried = await fixture.importer.processSharedFiles()
        XCTAssertEqual(retried.imported, [filename])
        XCTAssertTrue(try fixture.pendingJobs().isEmpty)
    }

    func testFailedSharedCopyRetainsTheJobAndASecondDrainCanRetryIt() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let bytes = Data("complete shared movie".utf8)
        let filename = "Retry Show - S01E01.mp4"
        let source = try fixture.source(filename, bytes: bytes)
        try fixture.inbox.stage(file: source, filename: filename, typeIdentifier: "public.mpeg-4")
        let inbox = fixture.inbox
        let failing = TelevisionFileImporter(documentsDirectory: fixture.documents, inboxProvider: { inbox }) { _, destination in
            try Data("partial".utf8).write(to: destination)
            throw SimulatedCopyFailure()
        }

        let failed = await failing.processSharedFiles()
        XCTAssertEqual(failed.failures.count, 1)
        XCTAssertTrue(failed.imported.isEmpty)
        XCTAssertTrue(try fixture.publishedNames().isEmpty)
        XCTAssertTrue(try fixture.stagingIsEmpty())
        let retained = try XCTUnwrap(try fixture.pendingJobs().first)
        XCTAssertEqual(try Data(contentsOf: retained.file), bytes)

        // Acquiring another consumer also checks that the failed drain released
        // its lease instead of permanently leaving the inbox busy.
        let retried = await fixture.importer.processSharedFiles()
        XCTAssertEqual(retried.imported, [filename])
        XCTAssertTrue(retried.failures.isEmpty)
        XCTAssertTrue(try fixture.pendingJobs().isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent(filename)), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testSharedDuplicateIsAcknowledgedAndInvalidJobIsRetained() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let filename = "Kept Show - S01E01.mp4"
        let kept = Data("keep existing bytes".utf8)
        try kept.write(to: fixture.documents.appendingPathComponent(filename))
        try fixture.inbox.stage(data: Data("duplicate bytes".utf8), filename: filename, typeIdentifier: "public.mpeg-4")
        try fixture.inbox.stage(data: Data("not media".utf8), filename: "Notes.txt", typeIdentifier: "public.plain-text")

        let report = await fixture.importer.processSharedFiles()

        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertEqual(report.skipped.count, 1)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(try fixture.pendingJobs().map(\.filename), ["Notes.txt"])
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent(filename)), kept)
    }

    func testSharedPlainVideoAndAudioAreImportedAndAcknowledged() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        try fixture.inbox.stage(data: Data("camera video".utf8), filename: "IMG_0042.MOV", typeIdentifier: "com.apple.quicktime-movie")
        try fixture.inbox.stage(data: Data("memo audio".utf8), filename: "New Recording.m4a", typeIdentifier: "com.apple.m4a-audio")

        let (updates, sender) = AsyncStream<TelevisionImportProgress>.makeStream()
        let report = await fixture.importer.processSharedFiles { sender.yield($0) }
        _ = await fixture.importer.processSharedFiles { sender.yield($0) }
        sender.finish()
        let progress = await updates.reduce(into: [TelevisionImportProgress]()) { $0.append($1) }
        XCTAssertEqual(progress, [.init(current: 1, total: 2), .init(current: 2, total: 2)],
                       "An empty shared inbox must not flash the activity indicator")

        XCTAssertEqual(report.imported.sorted(), ["IMG_0042.MOV", "New Recording.m4a"])
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(try fixture.pendingJobs().isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.documents.appendingPathComponent("IMG_0042.MOV")), Data("camera video".utf8))
        XCTAssertEqual(try fixture.publishedNames(), ["IMG_0042.MOV", "New Recording.m4a"])
    }

    func testAFileAddedByFinderDuringCopyIsKeptInsteadOfReplaced() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let filename = "Concurrent Show - S01E01.mp4"
        let source = try fixture.source(filename, bytes: Data("incoming movie".utf8))
        let destination = fixture.documents.appendingPathComponent(filename)
        let finderBytes = Data("Finder's movie".utf8)
        let inbox = fixture.inbox
        let importer = TelevisionFileImporter(documentsDirectory: fixture.documents, inboxProvider: { inbox }) { source, staged in
            try FileManager.default.copyItem(at: source, to: staged)
            try finderBytes.write(to: destination)
        }

        let report = await importer.importFiles([source])

        XCTAssertTrue(report.imported.isEmpty)
        XCTAssertEqual(report.skipped.count, 1)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: destination), finderBytes)
        XCTAssertEqual(try fixture.publishedNames(), [filename])
        XCTAssertTrue(try fixture.stagingIsEmpty())
    }

    func testUnavailableDocumentsDoesNotGuessAnotherLocationOrDiscardQueuedFiles() async throws {
        let fixture = try ImportFixture()
        defer { fixture.close() }
        let filename = "Unavailable Show - S01E01.mp4"
        let source = try fixture.source(filename)
        try fixture.inbox.stage(file: source, filename: filename, typeIdentifier: "public.mpeg-4")
        let inbox = fixture.inbox
        let unavailable = TelevisionFileImporter(documentsDirectory: nil, inboxProvider: { inbox })

        let direct = await unavailable.importFiles([source])
        let shared = await unavailable.processSharedFiles()

        XCTAssertEqual(direct.failures.count, 1)
        XCTAssertEqual(shared.failures.count, 1)
        XCTAssertTrue(direct.message.contains("Video storage is unavailable"))
        XCTAssertTrue(shared.message.contains("Video storage is unavailable"))
        XCTAssertTrue(direct.imported.isEmpty)
        XCTAssertTrue(shared.imported.isEmpty)
        XCTAssertTrue(try fixture.publishedNames().isEmpty)
        XCTAssertEqual(try fixture.pendingJobs().map(\.filename), [filename])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}

private struct SimulatedCopyFailure: Error {}

private final class ImportFixture {
    let root: URL
    let documents: URL
    let sources: URL
    let inbox: SharedInbox
    let importer: TelevisionFileImporter

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TelevisionImportTests-" + UUID().uuidString, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let sources = root.appendingPathComponent("Sources", isDirectory: true)
        let inbox = SharedInbox(container: root.appendingPathComponent("Shared", isDirectory: true), maximumFileBytes: nil)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        self.root = root
        self.documents = documents
        self.sources = sources
        self.inbox = inbox
        self.importer = TelevisionFileImporter(documentsDirectory: documents, inboxProvider: { inbox })
    }

    func source(_ filename: String, bytes: Data = Data("movie fixture bytes".utf8)) throws -> URL {
        let url = sources.appendingPathComponent(filename)
        try bytes.write(to: url)
        return url
    }

    func publishedNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".TelevisionImportStaging" }
            .map(\.lastPathComponent)
            .sorted()
    }

    func pendingJobs() throws -> [SharedInbox.Job] {
        let consumer = try inbox.acquireConsumer()
        defer { withExtendedLifetime(consumer) {} }
        return try consumer.entries().map { try consumer.job(at: $0) }
    }

    func stagingIsEmpty() throws -> Bool {
        let directory = documents.appendingPathComponent(".TelevisionImportStaging", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return true }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty
    }

    func close() {
        try? FileManager.default.removeItem(at: root)
    }
}
