import Foundation
import XCTest
@testable import Art2SlopFeature

final class TelevisionUserStorageTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }
    private var caches: URL { root.appendingPathComponent("Caches", isDirectory: true) }
    private var marker: URL { support.appendingPathComponent("Art2SlopSession.json") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func open() throws -> TelevisionUserStorage {
        try TelevisionUserStorage(support: support, caches: caches)
    }

    private func write(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(file.path.utf8).write(to: file)
    }

    func testFirstOpenAndUnconfirmedSignOutLeaveExistingStoresIntact() throws {
        var storage = try open()
        XCTAssertEqual(storage.directory, support.appendingPathComponent("OfflineMuttniks", isDirectory: true))
        XCTAssertEqual(storage.artwork, caches.appendingPathComponent("TelevisionArtwork", isDirectory: true))
        let history = storage.directory.appendingPathComponent("TelevisionAnalytics.sqlite")
        try write(history)
        try storage.finishSignOut()
        XCTAssertFalse(storage.isSigningOut)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try Data(contentsOf: history), Data(history.path.utf8))
    }

    func testRelaunchResumesOnlyTheConfirmedUsersCleanup() throws {
        var storage = try open()
        let stores = ["TelevisionLibrary.store", "TelevisionAnalytics.sqlite", "TelevisionWrapped.store", "TelevisionCore.sqlite"]
        for store in stores {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try write(storage.directory.appendingPathComponent(store + suffix))
            }
        }
        try write(storage.artwork.appendingPathComponent("frame.jpg"))
        let preserved = [
            root.appendingPathComponent("Documents/Show - S01E01.mp4"),
            root.appendingPathComponent("Documents/Music.m4a"),
            root.appendingPathComponent("AppGroup/PendingImports/movie.share/payload"),
            support.appendingPathComponent("Art2SlopInstallation/installation.json"),
            support.appendingPathComponent("OfflineMuttniks-other/file"),
            caches.appendingPathComponent("TelevisionArtwork-other/frame.jpg"),
        ]
        for file in preserved { try write(file) }

        try storage.beginSignOut()
        var resumed = try open()
        XCTAssertTrue(resumed.isSigningOut)
        XCTAssertEqual(resumed.directory, storage.directory)
        try resumed.beginSignOut()
        try resumed.finishSignOut()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.artwork.path))
        for file in preserved { XCTAssertEqual(try Data(contentsOf: file), Data(file.path.utf8)) }

        var fresh = try open()
        XCTAssertFalse(fresh.isSigningOut)
        XCTAssertNotEqual(fresh.directory, storage.directory)
        XCTAssertNotEqual(fresh.artwork, storage.artwork)
        XCTAssertEqual(fresh.directory, resumed.directory)
        XCTAssertEqual(fresh.artwork, resumed.artwork)
        // A retiring playback or artwork task can still hold an old URL.
        try write(storage.directory.appendingPathComponent("TelevisionLibrary.store"))
        try write(storage.artwork.appendingPathComponent("late.jpg"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.artwork.path))
        let nextHistory = fresh.directory.appendingPathComponent("TelevisionAnalytics.sqlite")
        try write(nextHistory)
        try fresh.finishSignOut()
        XCTAssertEqual(try Data(contentsOf: nextHistory), Data(nextHistory.path.utf8))
    }

    func testSecondSignOutCanResumeAfterOnlyTheStoreDirectoryWasRemoved() throws {
        var storage = try open()
        try storage.beginSignOut()
        try storage.finishSignOut()
        try write(storage.directory.appendingPathComponent("TelevisionLibrary.store"))
        try write(storage.artwork.appendingPathComponent("frame.jpg"))
        try storage.beginSignOut()
        try FileManager.default.removeItem(at: storage.directory)

        var interrupted = try open()
        XCTAssertTrue(interrupted.isSigningOut)
        XCTAssertEqual(interrupted.artwork, storage.artwork)
        try interrupted.finishSignOut()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.artwork.path))
        XCTAssertNotEqual(try open().directory, storage.directory)
        XCTAssertFalse(try open().isSigningOut)
    }

    func testFailedIntentWriteCannotAuthorizeDeletionAndCorruptMarkerBlocksOpening() throws {
        var storage = try open()
        let history = storage.directory.appendingPathComponent("TelevisionAnalytics.sqlite")
        try write(history)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
        XCTAssertThrowsError(try storage.beginSignOut())
        XCTAssertFalse(storage.isSigningOut)
        try storage.finishSignOut()
        XCTAssertEqual(try Data(contentsOf: history), Data(history.path.utf8))
        try FileManager.default.removeItem(at: marker)
        try Data("incomplete".utf8).write(to: marker)
        XCTAssertThrowsError(try open())
    }
}
