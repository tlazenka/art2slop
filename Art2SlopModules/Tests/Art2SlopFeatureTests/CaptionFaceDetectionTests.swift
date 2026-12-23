import UIKit
import XCTest
@testable import Art2SlopFeature

final class CaptionFaceDetectionTests: XCTestCase {
    func testReportsFaceCountsWithoutInferringThatNobodyIsPresent() {
        XCTAssertEqual(CaptionFaceDetector.Outcome.count(0).message, "No faces detected")
        XCTAssertEqual(CaptionFaceDetector.Outcome.count(1).message, "1 face detected")
        XCTAssertEqual(CaptionFaceDetector.Outcome.count(3).message, "3 faces detected")
    }

    func testMissingPixelsAreNotReportedAsZeroFaces() async {
        let result = await CaptionFaceDetector().detect(in: nil)
        XCTAssertEqual(result, .unavailable)
    }

    @MainActor
    func testCancelledDetectionDoesNotPublishAResult() async {
        let task = Task { @MainActor in await CaptionFaceDetector().detect(in: nil) }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
    }

    @MainActor
    func testUniformFrameHasNoFaces() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
            UIColor.gray.setFill()
            context.fill(bounds)
        }
        let result = await CaptionFaceDetector().detect(in: try XCTUnwrap(image.cgImage))
        #if targetEnvironment(simulator)
        if result == .unavailable { throw XCTSkip("Vision is unavailable on this simulator.") }
        #endif
        XCTAssertEqual(result, .count(0))
    }
}
