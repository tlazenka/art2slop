import UIKit
import XCTest
@testable import Art2SlopFeature

final class CaptionGenerationTests: XCTestCase {
    func testFirstApprovalStagesTheReviewedInputUntilConsentDismisses() throws {
        var generation = CaptionGeneration()
        let frame = UIImage()
        generation.askForConsent(frame: frame, caption: "")
        XCTAssertNil(generation.review)
        var transcript = CaptionTranscript(line: "First line", precedingLines: ["Earlier"], followingLines: ["Later"])
        generation.askForConsent(frame: frame, caption: transcript.selectedText)
        let review = try XCTUnwrap(generation.review)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)

        transcript.select((transcript.text as NSString).range(of: "Later"))
        generation.approve(review)
        XCTAssertNil(generation.review)
        XCTAssertFalse(generation.isPresentingPlayground)
        let request = try XCTUnwrap(generation.request)
        XCTAssertTrue(request.frame === frame)
        XCTAssertEqual(request.caption, "First line")

        generation.reviewDidDismiss(supported: true)
        XCTAssertTrue(generation.isPresentingPlayground)
        XCTAssertEqual(generation.request?.id, review.id)
        generation.playgroundDidDismiss(requestID: request.id)
        XCTAssertFalse(generation.isPresentingPlayground)
        XCTAssertNil(generation.request)
        XCTAssertNil(generation.generated)
        try present(&generation, frame: frame, caption: transcript.selectedText)
        XCTAssertEqual(generation.request?.caption, "Later")
    }

    func testCancelledReviewCannotOpenPlaygroundOrApproveTheNextSelection() throws {
        var generation = CaptionGeneration()
        let frame = UIImage()
        generation.askForConsent(frame: frame, caption: "First")
        let cancelled = try XCTUnwrap(generation.review)
        generation.review = nil
        generation.reviewDidDismiss(supported: true)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)

        generation.askForConsent(frame: frame, caption: "Second")
        generation.approve(cancelled)
        XCTAssertEqual(generation.review?.caption, "Second")
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)
    }

    func testLosingSupportDuringConsentDiscardsApproval() throws {
        var generation = CaptionGeneration()
        generation.askForConsent(frame: UIImage(), caption: "First")
        let review = try XCTUnwrap(generation.review)
        generation.approve(review)
        generation.reviewDidDismiss(supported: false)
        generation.reviewDidDismiss(supported: true)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)
    }

    func testRetryAfterMissedPresentationRequiresNewConsent() throws {
        var generation = CaptionGeneration()
        let frame = UIImage()
        try present(&generation, frame: frame, caption: "First")
        // Simulate a presentation that never calls completion or cancellation.
        try present(&generation, frame: frame, caption: "Second")
        XCTAssertEqual(generation.request?.caption, "Second")
    }

    func testLateCancellationDoesNotDiscardANewerReviewOrPresentation() throws {
        var generation = CaptionGeneration()
        let frame = UIImage()
        try present(&generation, frame: frame, caption: "First")
        let first = try XCTUnwrap(generation.request)
        generation.askForConsent(frame: frame, caption: "Second")
        generation.playgroundDidDismiss(requestID: first.id)
        let second = try XCTUnwrap(generation.review)
        generation.approve(second)
        generation.reviewDidDismiss(supported: true)
        generation.playgroundDidDismiss(requestID: first.id)
        XCTAssertTrue(generation.isPresentingPlayground)
        XCTAssertEqual(generation.request?.id, second.id)
    }

    private func present(_ generation: inout CaptionGeneration, frame: UIImage, caption: String) throws {
        generation.askForConsent(frame: frame, caption: caption)
        let review = try XCTUnwrap(generation.review)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)
        generation.approve(review)
        XCTAssertFalse(generation.isPresentingPlayground)
        generation.reviewDidDismiss(supported: true)
        XCTAssertTrue(generation.isPresentingPlayground)
    }

    @MainActor
    func testCompletionConsumesTemporaryImageAndCancellationOrFailureKeepsIt() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let frame = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        try XCTUnwrap(frame.pngData()).write(to: url)
        var generation = CaptionGeneration()
        try present(&generation, frame: frame, caption: "Hello")
        try generation.receive(temporaryFile: url)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let accepted = try XCTUnwrap(generation.generated)
        XCTAssertNotNil(accepted.pngData())
        XCTAssertTrue(generation.showGenerated)

        generation.showGenerated = false
        try present(&generation, frame: frame, caption: "Another version")
        generation.dismiss()
        XCTAssertFalse(generation.showGenerated)
        XCTAssertTrue(generation.generated === accepted)

        try present(&generation, frame: frame, caption: "Try again")
        try Data("Unreadable image".utf8).write(to: url)
        XCTAssertThrowsError(try generation.receive(temporaryFile: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.showGenerated)
        XCTAssertTrue(generation.generated === accepted)
    }
}
