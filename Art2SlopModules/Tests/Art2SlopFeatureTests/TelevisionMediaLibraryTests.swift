import Foundation
import SwiftData
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

/// Plain videos and audio use the package's SwiftData schema with a temporary
/// Documents folder and an in-memory store. No application files are touched.
final class TelevisionMediaLibraryTests: XCTestCase {
    @MainActor
    func testSignOutRescansTheSameMediaWithoutResumePositionsOrCurrentEpisode() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        try fixture.write("Show - S01E02.mp4")
        try fixture.write("Rain.m4a")
        var storage = try TelevisionUserStorage(
            support: fixture.root.appendingPathComponent("Support"), caches: fixture.root.appendingPathComponent("Caches")
        )
        func library(_ storage: TelevisionUserStorage) throws -> DataManager {
            let url = storage.directory.appendingPathComponent("TelevisionLibrary.store")
            return DataManager(fileManager: .default, container: try TelevisionLibraryStore.makeContainer(at: url),
                               documentsDirectory: fixture.documents, artworkDirectory: storage.artwork)
        }
        let original = try library(storage)
        let episodes = try await original.getTelevisionEpisodes()
        let files = try await original.getMediaFiles()
        let episode = try XCTUnwrap(episodes.first)
        let file = try XCTUnwrap(files.first)
        let progress = DataManagerPlaybackProgressStore(dataManager: original)
        try await progress.selectEpisode(episode)
        try await progress.savePosition(125, for: episode)
        try await progress.savePosition(43, for: file)

        try storage.beginSignOut()
        try storage.finishSignOut()
        let fresh = try library(storage)
        let newEpisodes = try await fresh.getTelevisionEpisodes()
        let newFiles = try await fresh.getMediaFiles()
        XCTAssertEqual(newEpisodes.map(\.id), [episode.id])
        XCTAssertEqual(newFiles.map(\.id), [file.id])
        let newProgress = DataManagerPlaybackProgressStore(dataManager: fresh)
        let videoPosition = try await newProgress.loadPosition(for: episode)
        let audioPosition = try await newProgress.loadPosition(for: file)
        let series = try await fresh.library.seriesSnapshot(named: episode.seriesName)
        XCTAssertEqual(videoPosition, 0)
        XCTAssertEqual(audioPosition, 0)
        XCTAssertNil(try XCTUnwrap(series).currentEpisode)
    }

    @MainActor
    func testScanListsPlainVideoAndAudioButNotEpisodesOrOtherItems() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        try fixture.write("Show - S01E01.mp4")
        try fixture.write("Radio - S02E01.m4a")
        try fixture.write("Holiday.mov")
        try fixture.write("bedtime story.m4a")
        try fixture.write("Notes.txt")
        for folder in ["Folder.mp4", ".TelevisionImportStaging"] {
            try FileManager.default.createDirectory(
                at: fixture.documents.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: false
            )
        }

        let files = try await fixture.dataManager.getMediaFiles()
        let episodes = try await fixture.dataManager.getTelevisionEpisodes()

        XCTAssertEqual(files.map(\.filename), ["bedtime story.m4a", "Holiday.mov"], "Sorted by title, ignoring case")
        XCTAssertEqual(files.map(\.title), ["bedtime story", "Holiday"])
        XCTAssertEqual(files.map(\.isAudio), [true, false])
        XCTAssertEqual(files.map(\.localUrl), [
            fixture.documents.appendingPathComponent("bedtime story.m4a"),
            fixture.documents.appendingPathComponent("Holiday.mov"),
        ])
        // The two scans never list the same file. An episode-named M4A stays in
        // the episode library, as the legacy movie scan has always listed it.
        XCTAssertEqual(episodes.map(\.localUrl.lastPathComponent), ["Radio - S02E01.m4a", "Show - S01E01.mp4"])
    }

    @MainActor
    func testPlainFileProgressIsSavedResetAndReturnedByTheNextScan() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        try fixture.write("Rain.m4a")
        let scanned = try await fixture.dataManager.getMediaFiles()
        let file = try XCTUnwrap(scanned.first)
        XCTAssertNil(file.timeWatched)
        let store = DataManagerPlaybackProgressStore(dataManager: fixture.dataManager)

        let unplayed = try await store.loadPosition(for: file)
        XCTAssertEqual(unplayed, 0)
        try await store.savePosition(321.5, for: file)
        let saved = try await store.loadPosition(for: file)
        XCTAssertEqual(saved, 321.5)
        let rescanned = try await fixture.dataManager.getMediaFiles()
        XCTAssertEqual(rescanned.map(\.timeWatched), [321.5])

        try await store.resetPosition(for: file)
        let reset = try await store.loadPosition(for: file)
        XCTAssertEqual(reset, 0)
        let records = try fixture.recordCount()
        XCTAssertEqual(records, 1, "Rescanning and saving reuse the file's single record")
    }

    @MainActor
    func testAPositionSavedBeforeAScanCreatesTheRecord() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        try fixture.write("Waves.mp3")
        let file = try XCTUnwrap(TelevisionMediaFile(at: fixture.documents.appendingPathComponent("Waves.mp3")))
        let store = DataManagerPlaybackProgressStore(dataManager: fixture.dataManager)

        let unknown = try await store.loadPosition(for: file)
        XCTAssertNil(unknown)
        try await store.savePosition(12, for: file)

        let scanned = try await fixture.dataManager.getMediaFiles()
        XCTAssertEqual(scanned.map(\.timeWatched), [12])
    }

    func testFilesTheLegacyScanListsAsEpisodesAreNotPlainFiles() {
        let documents = URL(fileURLWithPath: "/library", isDirectory: true)
        for name in ["Show - S01E02.mp4", " - S01E02.mp4", "Radio - S01E02.m4a"] {
            let url = documents.appendingPathComponent(name)
            XCTAssertTrue(FileManager.isMovieFilename(name) && TelevisionEpisode(at: url) != nil, name)
            XCTAssertNil(TelevisionMediaFile(at: url), name)
        }
        XCTAssertNil(TelevisionMediaFile(at: documents.appendingPathComponent("Show - S01E02.txt")))
        XCTAssertFalse(FileManager.isMovieFilename("Radio - S01E02.mp3"))
        XCTAssertEqual(TelevisionMediaFile(at: documents.appendingPathComponent("Radio - S01E02.mp3"))?.isAudio, true)
        XCTAssertEqual(TelevisionMediaFile(at: documents.appendingPathComponent("Bedtime.m4a"))?.isAudio, true)
        XCTAssertEqual(TelevisionMediaFile(at: documents.appendingPathComponent("IMG_0042.MOV"))?.title, "IMG_0042")
    }

    func testAudioEpisodesAndFilesShowTheAudioPlaceholder() throws {
        let documents = URL(fileURLWithPath: "/library", isDirectory: true)
        let audioEpisode = try XCTUnwrap(TelevisionEpisode(at: documents.appendingPathComponent("Radio - S01E02.m4a")))
        let videoEpisode = try XCTUnwrap(TelevisionEpisode(at: documents.appendingPathComponent("Show - S01E02.mp4")))
        let audioFile = try XCTUnwrap(TelevisionMediaFile(at: documents.appendingPathComponent("Rain.mp3")))
        XCTAssertTrue(PlaybackMedia.episode(audioEpisode).isAudio)
        XCTAssertFalse(PlaybackMedia.episode(videoEpisode).isAudio)
        XCTAssertTrue(PlaybackMedia.file(audioFile).isAudio)
        XCTAssertEqual(PlaybackMedia.episode(audioEpisode).noun, "episode")
        XCTAssertEqual(PlaybackMedia.file(audioFile).noun, "audio file")
    }

    @MainActor
    func testALibraryStoreThatCannotBeOpenedIsReplacedAndScannedAgain() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        let url = fixture.root.appendingPathComponent("TelevisionLibrary.store")
        try Data("not a SwiftData store".utf8).write(to: url)
        try fixture.write("Rain.m4a")

        let container = try TelevisionLibraryStore.makeContainer(at: url)
        let dataManager = DataManager(fileManager: .default, container: container, documentsDirectory: fixture.documents)
        let files = try await dataManager.getMediaFiles()

        XCTAssertEqual(files.map(\.filename), ["Rain.m4a"])
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<LibraryMediaFile>()), 1)
    }

    @MainActor
    func testLibraryValuesListPlayableEpisodesInSeasonOrder() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        try fixture.write("Show - S01E02.mp4")
        try fixture.write("Show - S01E01.mp4")
        try fixture.write("Other - S02E01.mp4")
        let episodes = try await fixture.dataManager.getTelevisionEpisodes()
        let playable = Set(episodes.filter { $0.seriesName != "Other" }.map(\.localUrl))

        let series = try await fixture.dataManager.getLibraryValues(playable: playable)

        XCTAssertEqual(series.map(\.seriesName), ["Show"], "A series with no playable episode is left out")
        XCTAssertEqual(series.first?.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertEqual(series.first?.id, "show")
    }

    @MainActor
    func testEpisodesOfOneSeriesShareItsRecordWhateverTheirNameCase() async throws {
        let fixture = try MediaLibraryFixture()
        defer { fixture.close() }
        try fixture.write("Café Show - S01E01.mp4")
        try fixture.write("cafe show - S01E02.mp4")

        let episodes = try await fixture.dataManager.getTelevisionEpisodes()

        XCTAssertEqual(episodes.count, 2)
        let context = ModelContext(fixture.container)
        let series = try context.fetch(FetchDescriptor<LibrarySeries>())
        XCTAssertEqual(series.count, 1, "Series names match ignoring case and diacritics, as before")
        XCTAssertEqual(series.first?.episodes.count, 2)
    }
}

@MainActor
private final class MediaLibraryFixture {
    let root: URL
    let documents: URL
    let container: ModelContainer
    let dataManager: DataManager

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionMediaLibraryTests-" + UUID().uuidString, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let container = try TelevisionLibraryStore.makeContainer(at: nil)
        self.root = root
        self.documents = documents
        self.container = container
        self.dataManager = DataManager(fileManager: .default, container: container, documentsDirectory: documents)
    }

    func write(_ filename: String) throws {
        try Data("media fixture: \(filename)".utf8).write(to: documents.appendingPathComponent(filename))
    }

    func recordCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<LibraryMediaFile>())
    }

    func close() {
        try? FileManager.default.removeItem(at: root)
    }
}
