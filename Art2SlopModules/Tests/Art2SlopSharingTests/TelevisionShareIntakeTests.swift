import Foundation
import ShareInbox
import UniformTypeIdentifiers
import XCTest
@testable import Art2SlopSharing

final class TelevisionShareIntakeTests: XCTestCase {
    @MainActor
    func testMovieRepresentationCopiesTheFileAndPreservesSuggestedEpisodeName() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let contents = Data("file-backed movie fixture".utf8)
        let source = try fixture.file("temporary-export.mp4", contents: contents)
        let provider = movieProvider(file: source, suggestedName: "A.Series - S01E02")

        let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(report.message.contains("Open art2slop"))
        let job = try XCTUnwrap(fixture.jobs().first)
        XCTAssertEqual(job.filename, "A.Series - S01E02.mp4")
        XCTAssertNotEqual(job.file, source)
        // Only the inbox's owned copy is needed after the provider finishes.
        try FileManager.default.removeItem(at: source)
        XCTAssertEqual(try Data(contentsOf: job.file), contents)
    }

    @MainActor
    func testSpecificMovieRepresentationKeepsItsTypeWhenSuggestedSuffixDiffers() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let source = try fixture.file("temporary-export.mp4")
        let provider = movieProvider(file: source, suggestedName: "Series - S02E03.mov")

        let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try fixture.jobs().map(\.filename), ["Series - S02E03.mp4"])
    }

    @MainActor
    func testFileURLFallbackAcceptsMoviesAndRejectsOtherFiles() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let movie = try fixture.file("Series - S03E04.mov")
        let text = try fixture.file("Series - S03E05.txt")
        let movieProvider = NSItemProvider(item: movie as NSURL, typeIdentifier: UTType.fileURL.identifier)
        movieProvider.suggestedName = "A generic host title"
        let textProvider = NSItemProvider(item: text as NSURL, typeIdentifier: UTType.fileURL.identifier)

        let report = try await TelevisionMediaShareIntake.receive([item(movieProvider, textProvider)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.failures[0].contains("not a video or audio file"))
        XCTAssertEqual(try fixture.jobs().map(\.filename), [movie.lastPathComponent])
    }

    @MainActor
    func testInvalidOrUnsafeEpisodeNamesAreRejectedBeforePublication() async throws {
        for name in [
            " - S01E02.mp4",
            "Folder/Series - S01E02.mp4",
            String(repeating: "A", count: 121) + " - S01E02.mp4"
        ] {
            let fixture = try ShareIntakeFixture()
            defer { fixture.close() }
            let source = try fixture.file("temporary-export.mp4")
            let provider = movieProvider(file: source, suggestedName: name)

            let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

            XCTAssertEqual(report.saved, 0, name)
            XCTAssertEqual(report.failures.count, 1, name)
            XCTAssertTrue(report.failures[0].contains("Series - S01E02.mp4"), name)
            XCTAssertTrue(try fixture.jobs().isEmpty, "Rejected names must not leave invisible inbox jobs")
        }
    }

    @MainActor
    func testPartialSuccessReportsAnUnsupportedAttachmentWithoutDiscardingTheMovie() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let source = try fixture.file("temporary-export.mp4")
        let movie = movieProvider(file: source, suggestedName: "Series - S01E02.mp4")
        let text = NSItemProvider(item: "A shared note" as NSString, typeIdentifier: UTType.plainText.identifier)

        let report = try await TelevisionMediaShareIntake.receive([item(text, movie)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.message.contains("Saved 1 file"))
        XCTAssertTrue(report.message.contains("Not saved:"))
        XCTAssertEqual(try fixture.jobs().count, 1)
    }

    @MainActor
    func testEmptyInputExplainsWhatCanBeShared() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }

        let report = try await TelevisionMediaShareIntake.receive([], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 0)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.message.contains("No video or audio files were supplied"))
        XCTAssertTrue(report.message.contains("MP4"))
        XCTAssertTrue(try fixture.jobs().isEmpty)
    }

    @MainActor
    func testCancelledIntakeDoesNotStartPublishingAttachments() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let source = try fixture.file("temporary-export.mp4")
        let provider = movieProvider(file: source, suggestedName: "Series - S01E02.mp4")
        let extensionItem = item(provider)

        let intake = Task { @MainActor in
            try await TelevisionMediaShareIntake.receive([extensionItem], inbox: fixture.inbox)
        }
        intake.cancel()
        do {
            _ = try await intake.value
            XCTFail("Cancelled intake unexpectedly succeeded")
        } catch is CancellationError {
            // Expected: the cancellation boundary runs before provider loading.
        }
        XCTAssertTrue(try fixture.jobs().isEmpty)
    }

    @MainActor
    func testPhotosStyleVideoKeepsItsTitleAndTheRepresentationExtension() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let contents = Data("camera video".utf8)
        let source = try fixture.file("8F0C2D4E-export.MOV", contents: contents)
        let provider = mediaProvider(file: source, type: .quickTimeMovie, suggestedName: "IMG_0042")

        let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        XCTAssertTrue(report.failures.isEmpty)
        let job = try XCTUnwrap(fixture.jobs().first)
        // The provider may name its temporary copy after the title, with the
        // type's own lowercase extension, so compare the extension loosely.
        XCTAssertEqual((job.filename as NSString).deletingPathExtension, "IMG_0042")
        XCTAssertEqual((job.filename as NSString).pathExtension.lowercased(), "mov")
        XCTAssertEqual(try Data(contentsOf: job.file), contents)
    }

    @MainActor
    func testAudioRepresentationIsSavedUnderItsTitle() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let source = try fixture.file("recording.m4a")
        let provider = mediaProvider(file: source, type: .mpeg4Audio, suggestedName: "Bedtime Story")

        let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try fixture.jobs().map(\.filename), ["Bedtime Story.m4a"])
    }

    @MainActor
    func testPlainTitlesBecomeVisibleSingleComponentFilenames() async throws {
        for (title, expected) in [
            ("Trip 1/2", "Trip 1 2.mp4"),
            ("Show/S01E02", "Show S01E02.mp4"),
            ("..Night", "Night.mp4"),
        ] {
            let fixture = try ShareIntakeFixture()
            defer { fixture.close() }
            let source = try fixture.file("temporary-export.mp4")
            let provider = mediaProvider(file: source, type: .mpeg4Movie, suggestedName: title)

            let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

            XCTAssertEqual(report.saved, 1, title)
            XCTAssertEqual(try fixture.jobs().map(\.filename), [expected], title)
        }
    }

    @MainActor
    func testABlankTitleStillGivesAVisibleName() async throws {
        let fixture = try ShareIntakeFixture()
        defer { fixture.close() }
        let source = try fixture.file("temporary-export.mp4")
        let provider = mediaProvider(file: source, type: .mpeg4Movie, suggestedName: "   ")

        let report = try await TelevisionMediaShareIntake.receive([item(provider)], inbox: fixture.inbox)

        XCTAssertEqual(report.saved, 1)
        // The representation's own name is used, which is either the source's
        // or one the provider made for its temporary copy.
        let filename = try XCTUnwrap(fixture.jobs().first?.filename)
        let stem = (filename as NSString).deletingPathExtension
        XCTAssertEqual((filename as NSString).pathExtension, "mp4")
        XCTAssertFalse(stem.isEmpty)
        XCTAssertEqual(stem, stem.trimmingCharacters(in: .whitespacesAndNewlines), filename)
    }

    func testPlainFilenamesAreBoundedVisibleAndNeverEmpty() {
        let long = String(repeating: "Night Rain ", count: 20)
        let bounded = TelevisionMediaShareIntake.plainFilename(stem: long, extension: "m4a", kind: .audio)
        XCTAssertLessThanOrEqual(bounded.count, 120)
        XCTAssertTrue(bounded.hasSuffix(".m4a"))
        XCTAssertFalse((bounded as NSString).deletingPathExtension.hasSuffix(" "), "A cut title does not end on a space")
        XCTAssertEqual(TelevisionMediaShareIntake.plainFilename(stem: ". Night", extension: "mp4", kind: .video), "Night.mp4")
        XCTAssertEqual(TelevisionMediaShareIntake.plainFilename(stem: "\u{0}", extension: "m4a", kind: .audio), "Shared Audio.m4a")
        XCTAssertEqual(TelevisionMediaShareIntake.plainFilename(stem: ".", extension: "mov", kind: .video), "Shared Video.mov")
    }

    func testAudioIsClassifiedFirstAndEpisodesKeepTheLegacyMovieRule() {
        // MPEG-4 audio also conforms to public.movie; it is still audio.
        XCTAssertEqual(TelevisionMediaKind(type: .mpeg4Audio), .audio)
        XCTAssertEqual(TelevisionMediaKind(type: .mp3), .audio)
        XCTAssertEqual(TelevisionMediaKind(type: .quickTimeMovie), .video)
        XCTAssertEqual(TelevisionMediaKind(type: .mpeg4Movie), .video)
        XCTAssertNil(TelevisionMediaKind(type: .plainText))
        XCTAssertEqual(TelevisionMediaFileName(filename: "New Recording.m4a")?.kind, .audio)
        XCTAssertEqual(TelevisionMediaFileName(filename: "IMG_0042.MOV")?.kind, .video)
        XCTAssertNil(TelevisionMediaFileName(filename: "Notes.txt"))
        XCTAssertNil(TelevisionMediaFileName(filename: "Holiday"))
        // Episode identity is the legacy movie scan's: an M4A can be one, MP3 cannot.
        XCTAssertNotNil(TelevisionMediaFileName(filename: "Show - S01E02.mp4")?.episode)
        XCTAssertNotNil(TelevisionMediaFileName(filename: "Radio - S01E02.m4a")?.episode)
        XCTAssertNil(TelevisionMediaFileName(filename: "Radio - S01E02.mp3")?.episode)
        XCTAssertNil(TelevisionMediaFileName(filename: "Show S01E02.mp4")?.episode, "Episode names need a hyphen")
        XCTAssertEqual(TelevisionMediaFileName.numbered("Clip.mov", 1), "Clip.mov")
        XCTAssertEqual(TelevisionMediaFileName.numbered("Clip.mov", 2), "Clip 2.mov")
    }

    private func movieProvider(file: URL, suggestedName: String) -> NSItemProvider {
        mediaProvider(file: file, type: .mpeg4Movie, suggestedName: suggestedName)
    }

    private func mediaProvider(file: URL, type: UTType, suggestedName: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = suggestedName
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            completion(file, false, nil)
            return nil
        }
        return provider
    }

    private func item(_ providers: NSItemProvider...) -> NSExtensionItem {
        let item = NSExtensionItem()
        item.attachments = providers
        return item
    }
}

private struct ShareIntakeFixture {
    let root: URL
    let inbox: SharedInbox

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TelevisionShareIntakeTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
        self.inbox = SharedInbox(container: root.appendingPathComponent("inbox", isDirectory: true), maximumFileBytes: nil)
    }

    func file(_ filename: String, contents: Data = Data("movie fixture".utf8)) throws -> URL {
        let file = root.appendingPathComponent(filename)
        try contents.write(to: file)
        return file
    }

    func jobs() throws -> [SharedInbox.Job] {
        let consumer = try inbox.acquireConsumer()
        return try consumer.entries().map { try consumer.job(at: $0) }
    }

    func close() { try? FileManager.default.removeItem(at: root) }
}
