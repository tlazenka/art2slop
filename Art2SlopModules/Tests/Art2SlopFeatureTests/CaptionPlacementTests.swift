import XCTest
@testable import Art2SlopFeature

final class CaptionPlacementTests: XCTestCase {
    func testBubbleStaysInsideThePictureAtEachEdge() {
        let bounds = CGRect(x: 10, y: 8, width: 300, height: 160)
        let bubble = CGSize(width: 116, height: 52)
        for x in [-1.0, 0.0, 0.5, 1.0, 2.0] {
            for y in [-1.0, 0.0, 0.5, 1.0, 2.0] {
                let placement = CaptionPlacement().moved(to: CGPoint(x: x * 320, y: y * 176),
                                                         in: CGSize(width: 320, height: 176))
                let origin = placement.origin(for: bubble, in: bounds)
                XCTAssertTrue(bounds.contains(CGRect(origin: origin, size: bubble)))
            }
        }
    }

    func testPreviewPositionScalesToExportAndPortraitFrames() {
        let size = CGSize(width: 360, height: 200)
        let placement = CaptionPlacement().moved(to: CGPoint(x: 90, y: 100), in: size)
        XCTAssertEqual(placement.center, CGPoint(x: 0.25, y: 0.5))
        let preview = placement.origin(for: CGSize(width: 100, height: 40),
                                       in: CGRect(x: 0, y: 0, width: 360, height: 200))
        let export = placement.origin(for: CGSize(width: 500, height: 200),
                                      in: CGRect(x: 0, y: 0, width: 1_800, height: 1_000))
        XCTAssertEqual(export, CGPoint(x: preview.x * 5, y: preview.y * 5))
        let portrait = placement.origin(for: CGSize(width: 100, height: 40),
                                        in: CGRect(x: 0, y: 0, width: 200, height: 360))
        XCTAssertEqual(portrait, CGPoint(x: 0, y: 160))
        XCTAssertEqual(placement.moved(to: .zero, in: .zero), placement)
        XCTAssertEqual(placement.moved(by: .zero, in: size), placement)
        XCTAssertEqual(placement.moved(by: CGSize(width: 90, height: -50), in: size).center,
                       CGPoint(x: 0.5, y: 0.25))
    }
}
