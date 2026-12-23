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

    func testTipFollowsBubbleUntilDraggedThenStaysPinnedToThePicture() {
        let size = CGSize(width: 360, height: 200)
        let bubble = CGRect(x: 40, y: 30, width: 100, height: 40)
        let movedBubble = bubble.offsetBy(dx: 60, dy: 30)
        let placement = CaptionPlacement().moved(to: CGPoint(x: bubble.midX, y: bubble.midY), in: size)
        let delta = CGSize(width: 60, height: 30)
        let first = placement.tip(for: bubble, in: size, unit: 1)
        let moved = placement.moved(by: delta, in: size)
        XCTAssertNil(moved.arrowTarget)
        XCTAssertEqual(moved.tip(for: movedBubble, in: size, unit: 1), CGPoint(x: first.x + 60, y: first.y + 30))

        let target = CGPoint(x: 270, y: 150)
        let pinned = placement.pointing(at: target, in: size)
        XCTAssertEqual(pinned.center, placement.center)
        XCTAssertEqual(pinned.arrowTarget, CGPoint(x: 0.75, y: 0.75))
        XCTAssertEqual(pinned.moved(by: delta, in: size).tip(for: movedBubble, in: size, unit: 1), target)
        XCTAssertEqual(pinned.moved(to: .zero, in: size).arrowTarget, pinned.arrowTarget)
    }

    func testPinnedTipAndBaseScaleFromPreviewToExport() throws {
        let size = CGSize(width: 360, height: 200)
        let placement = CaptionPlacement().pointing(at: CGPoint(x: 270, y: 150), in: size)
        func tail(scale: CGFloat) throws -> CaptionTail {
            let frame = CGSize(width: size.width * scale, height: size.height * scale)
            let bubble = CGRect(x: 80 * scale, y: 30 * scale, width: 200 * scale, height: 60 * scale)
            let tip = placement.tip(for: bubble, in: frame, unit: scale)
            return try XCTUnwrap(CaptionTail(bubble: bubble, tip: tip, unit: scale))
        }
        let preview = try tail(scale: 1)
        let export = try tail(scale: 5)
        XCTAssertEqual(export.tip, CGPoint(x: 1_350, y: 750))
        XCTAssertEqual(export.start, CGPoint(x: preview.start.x * 5, y: preview.start.y * 5))
        XCTAssertEqual(export.end, CGPoint(x: preview.end.x * 5, y: preview.end.y * 5))
    }

    func testTipClampsDuringDragAndOnRelease() {
        let size = CGSize(width: 360, height: 200)
        let bubble = CGRect(x: 100, y: 20, width: 120, height: 60)
        let placement = CaptionPlacement().pointing(at: CGPoint(x: 180, y: 100), in: size)
        let drag = CGSize(width: -400, height: 300)
        XCTAssertEqual(placement.tip(for: bubble, in: size, unit: 1, translation: drag), CGPoint(x: 0, y: 200))
        let pinned = placement.pointing(at: CGPoint(x: 400, y: -100), in: size)
        XCTAssertEqual(pinned.arrowTarget, CGPoint(x: 1, y: 0))
        XCTAssertEqual(pinned.tip(for: bubble, in: size, unit: 1), CGPoint(x: 360, y: 0))
        XCTAssertEqual(pinned.pointing(at: .zero, in: .zero), pinned)
        XCTAssertEqual(pinned.pointing(at: CGPoint(x: CGFloat.nan, y: 0), in: size), pinned)
    }

    func testTailJoinsTheFacingEdgeOnAllFourSides() throws {
        let bubble = CGRect(x: 100, y: 60, width: 160, height: 80)
        for tip in [CGPoint(x: 10, y: 100), CGPoint(x: 350, y: 100),
                    CGPoint(x: 180, y: 10), CGPoint(x: 180, y: 190)] {
            let tail = try XCTUnwrap(CaptionTail(bubble: bubble, tip: tip, unit: 1))
            XCTAssertEqual(tail.tip, tip)
            XCTAssertNotEqual(tail.start, tail.end)
            XCTAssertTrue(bubble.contains(tail.start))
            XCTAssertTrue(bubble.contains(tail.end))
            if tip.y == bubble.midY {
                XCTAssertEqual(tail.start.x, tail.end.x)
                XCTAssertEqual(tail.start.x < bubble.midX, tip.x < bubble.midX)
            } else {
                XCTAssertEqual(tail.start.y, tail.end.y)
                XCTAssertEqual(tail.start.y < bubble.midY, tip.y < bubble.midY)
            }
        }
    }

    func testCoveredTipHidesTailAndReappearsAtTheSamePoint() throws {
        let frame = CGRect(x: 0, y: 0, width: 360, height: 200)
        let target = CGPoint(x: 180, y: 100)
        let covered = CaptionPlacement().pointing(at: target, in: frame.size).moved(to: target, in: frame.size)
        func tail(for placement: CaptionPlacement) -> CaptionTail? {
            let size = CGSize(width: 100, height: 40)
            let bubble = CGRect(origin: placement.origin(for: size, in: frame), size: size)
            return CaptionTail(bubble: bubble, tip: placement.tip(for: bubble, in: frame.size, unit: 1), unit: 1)
        }
        XCTAssertNil(tail(for: covered))
        let uncovered = covered.moved(by: CGSize(width: 0, height: -60), in: frame.size)
        XCTAssertEqual(try XCTUnwrap(tail(for: uncovered)).tip, target)
    }
}
