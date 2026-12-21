import AVFoundation
import XCTest
@testable import Art2SlopFeature

final class TranscriptFrameLoaderTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")

    func testRequestUsesTheLineTimeAndPreservesOrientation() throws {
        let (generator, time) = try TranscriptFrameLoader.request(url: file, at: 12.345)
        XCTAssertEqual(time, CMTime(value: 12_345, timescale: 1_000))
        XCTAssertEqual(generator.requestedTimeToleranceBefore, .zero)
        XCTAssertEqual(generator.requestedTimeToleranceAfter, .zero)
        XCTAssertTrue(generator.appliesPreferredTrackTransform)
        XCTAssertEqual(generator.maximumSize, CGSize(width: 1_920, height: 1_920))
    }

    func testRejectsNonlocalSourcesAndInvalidTimestamps() throws {
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/movie.mov"))
        XCTAssertThrowsError(try TranscriptFrameLoader.request(url: remote, at: 0))
        for time in [-1.0, .infinity, .nan] {
            XCTAssertThrowsError(try TranscriptFrameLoader.request(url: file, at: time))
        }
    }

    func testUnreadableVideoFailsWithoutChangingTheFile() async throws {
        let bytes = Data("invalid video".utf8)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try await TranscriptFrameLoader.load(url: file, at: 0)
            XCTFail("Expected decoding to fail")
        } catch {
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testCancellationBeforeLoading() async throws {
        let task = Task { [file] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TranscriptFrameLoader.load(url: file, at: 0)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }
}
