import SwiftUI
import UIKit
import XCTest
@testable import Art2SlopFeature

final class CaptionPictureTests: XCTestCase {
    @MainActor
    func testShareRendersTheEditedBubbleAtImageResolution() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let size = CGSize(width: 320, height: 180)
        let background = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        var caption = FrameCaption(transcript: CaptionTranscript(line: "Coffee, please.", followingLines: ["With milk?"]))
        XCTAssertEqual(caption.message, "Coffee, please.")
        let first = try CaptionPicture(image: background, caption: caption).pngData()
        caption.transcript.select(NSRange(location: 0, length: 6))
        XCTAssertEqual(caption.message, "Coffee")
        XCTAssertNotEqual(first, try CaptionPicture(image: background, caption: caption).pngData())
        caption.transcript.reset()
        let exported = try XCTUnwrap(UIImage(data: first)?.cgImage)
        XCTAssertEqual(exported.width, 640)
        XCTAssertEqual(exported.height, 360)

        caption.fill = .yellow
        let recolored = try CaptionPicture(image: background, caption: caption).pngData()
        XCTAssertNotEqual(first, recolored)
        caption.fontDescriptor = UIFont.monospacedSystemFont(ofSize: 10, weight: .bold).fontDescriptor
        let picked = try CaptionPicture(image: background, caption: caption).pngData()
        XCTAssertNotEqual(recolored, picked)
        caption.size = 26
        let resized = try CaptionPicture(image: background, caption: caption).pngData()
        XCTAssertNotEqual(picked, resized)
        caption.ink = .blue
        let restyled = try CaptionPicture(image: background, caption: caption).pngData()
        XCTAssertNotEqual(resized, restyled)
        caption.placement.center = CGPoint(x: 1, y: 1)
        XCTAssertNotEqual(try CaptionPicture(image: background, caption: caption).pngData(), restyled)
    }
}
