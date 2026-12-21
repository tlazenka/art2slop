import AVFoundation
import Foundation
import XCTest
@testable import Art2SlopFeature

final class AVPlaybackPlayerTests: XCTestCase {
    @MainActor
    func testUnplayableLocalFilesReportNativeItemFailureWithoutStartingPlayback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appendingPathComponent("Missing - S01E01.mp4")
        let corrupt = directory.appendingPathComponent("Corrupt - S01E01.mp4")
        try Data("This file is not a movie.".utf8).write(to: corrupt)
        for url in [missing, corrupt] {
            let transport = AVPlaybackPlayer()
            let item = AVPlayerItem(url: url)
            // Subscription is installed before associating the item, even
            // though the async consumer cannot begin until this actor yields.
            let values = transport.itemStatusValues(of: item)
            let failed = expectation(description: "Native item failed")
            var nativeError: Error?
            let task = Task { @MainActor in
                for await status in values {
                    if status == .failed {
                        nativeError = transport.error(for: item)
                        failed.fulfill()
                        return
                    }
                }
            }
            defer { task.cancel(); transport.replaceCurrentItem(with: nil) }
            transport.replaceCurrentItem(with: item)
            await fulfillment(of: [failed], timeout: 10)
            await task.value
            XCTAssertNotNil(nativeError)
            XCTAssertEqual(item.status, .failed)
            XCTAssertEqual(transport.timeControlStatus, .paused)
        }
    }

    @MainActor
    func testItemEventsAreBufferedScopedAndCancelIndependently() async throws {
        let transport = AVPlaybackPlayer()
        let observed = AVPlayerItem(url: URL(fileURLWithPath: "/Observed.mp4"))
        let other = AVPlayerItem(url: URL(fileURLWithPath: "/Other.mp4"))
        let expected = NSError(domain: "AVPlaybackPlayerTests", code: 17)
        let ends = transport.endEvents(of: observed)
        let failures = transport.failuresToEnd(of: observed)
        let center = NotificationCenter.default
        // Publish before starting either task. End/failure events must survive
        // this gap, unlike a consumer that has not subscribed yet.
        center.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: other)
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: other)
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: observed,
                    userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: expected])
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: observed)
        center.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: observed)
        var received: [PlaybackFailure] = []
        var completions = 0
        let failureTask = Task { @MainActor in
            for await failure in failures { received.append(failure) }
        }
        let endTask = Task { @MainActor in
            for await _ in ends { completions += 1 }
        }
        defer { failureTask.cancel(); endTask.cancel() }
        await waitUntil { received.count == 2 && completions == 1 }
        let receivedError = try XCTUnwrap(received.first?.error)
        XCTAssertTrue((receivedError as NSError) === expected)
        XCTAssertNil(received[1].error)
        failureTask.cancel()
        await failureTask.value
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: observed)
        center.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: observed)
        await waitUntil { completions == 2 }
        XCTAssertEqual(received.count, 2)
        endTask.cancel()
        await endTask.value
    }

    @MainActor
    func testSessionResetStreamSurvivesPlayerRebuildAndCancelsWithItsConsumer() async {
        let transport = AVPlaybackPlayer()
        let values = transport.mediaServicesResetEvents()
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default
        var resets = 0
        let task = Task { @MainActor in
            for await _ in values {
                XCTAssertTrue(Thread.isMainThread)
                resets += 1
            }
        }
        defer { task.cancel() }
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: NSObject())
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        await waitUntil { resets == 1 }
        let oldPlayer = transport.player
        transport.rebuildPlayer()
        XCTAssertFalse(transport.player === oldPlayer)
        let posted = expectation(description: "Background reset posted")
        DispatchQueue.global().async {
            NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification,
                                            object: AVAudioSession.sharedInstance())
            posted.fulfill()
        }
        await fulfillment(of: [posted], timeout: 5)
        await waitUntil { resets == 2 }
        task.cancel()
        await task.value
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        XCTAssertEqual(resets, 2)
    }

    @MainActor
    func testOldPeriodicStreamsRemoveTheirTokensFromTheirOriginalPlayer() async {
        let original = AVPlayer()
        let transport = AVPlaybackPlayer(player: original)
        let times = transport.timeValues(every: 0.5)
        let statuses = transport.playerStatusValues()
        let timeTask = Task { for await _ in times {} }
        let statusTask = Task { for await _ in statuses {} }
        transport.rebuildPlayer()
        XCTAssertFalse(transport.player === original)
        XCTAssertNil(original.currentItem)
        XCTAssertEqual(transport.status, .unknown)
        timeTask.cancel()
        statusTask.cancel()
        await timeTask.value
        await statusTask.value
        // A periodic token removed from the replacement player would raise a
        // native exception. Cancellation must retain its originating player.
        var iterator = transport.playerStatusValues().makeAsyncIterator()
        let initial = await iterator.next()
        XCTAssertEqual(initial, .unknown)
    }
}
