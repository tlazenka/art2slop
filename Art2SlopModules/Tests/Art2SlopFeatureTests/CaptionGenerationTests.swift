import UIKit
import XCTest
@testable import Art2SlopFeature

final class CaptionGenerationTests: XCTestCase {
    func testGenerationRequiresTranscriptText() {
        var generation = CaptionGeneration()
        generation.speaker = .meryl
        for caption in ["", "  \n"] {
            generation.prepare(frame: UIImage(), caption: caption)
            XCTAssertNil(generation.request)
            XCTAssertFalse(generation.isPresentingPlayground)
        }
    }

    func testSpeakerQuotesOnlyTheSelectedWordsInThePromptAndStartsOffForEachEditor() {
        var generation = CaptionGeneration()
        let frame = UIImage()
        var transcript = CaptionTranscript(line: "First line", followingLines: ["I need a coffee before work."])
        let saying = "I need a coffee"
        transcript.select((transcript.text as NSString).range(of: saying))
        XCTAssertEqual(generation.speaker, .off)
        let prompts = [
            saying,
            "\"I need a coffee\", as spoken by Meryl Stroop",
            "\"I need a coffee\", as spoken by Pope Urban VI",
            "\"I need a coffee\", as spoken by Teddy Riley",
        ]
        XCTAssertEqual(CaptionGeneration.Speaker.allCases.count, prompts.count)
        for (speaker, expected) in zip(CaptionGeneration.Speaker.allCases, prompts) {
            generation.speaker = speaker
            generation.prepare(frame: frame, caption: transcript.selectedText)
            generation.speaker = .off
            XCTAssertEqual(generation.request?.prompt, expected)
            XCTAssertEqual(transcript.selectedText, saying)
        }
        generation.prepare(frame: frame, caption: transcript.selectedText)
        XCTAssertEqual(generation.request?.prompt, saying)
    }

    func testFirstTapStagesTheOriginalAndSelectedWordsForTheSystemSheet() throws {
        var generation = CaptionGeneration()
        let frame = UIImage()
        var transcript = CaptionTranscript(line: "First line", precedingLines: ["Earlier"], followingLines: ["Later"])
        generation.prepare(frame: frame, caption: transcript.selectedText)
        XCTAssertFalse(generation.isPresentingPlayground)
        let request = try XCTUnwrap(generation.request)
        transcript.select((transcript.text as NSString).range(of: "Later"))
        generation.present(requestID: request.id, supported: true)
        XCTAssertTrue(generation.isPresentingPlayground)
        XCTAssertTrue(generation.request?.frame === frame)
        XCTAssertEqual(generation.request?.prompt, "First line")

        generation.cancel(requestID: request.id)
        XCTAssertFalse(generation.isPresentingPlayground)
        XCTAssertNil(generation.request)
        XCTAssertNil(generation.generated)
        try present(&generation, frame: frame, caption: transcript.selectedText)
        XCTAssertEqual(generation.request?.prompt, "Later")
    }

    func testLosingSupportBeforePresentationClearsRequest() throws {
        var generation = CaptionGeneration()
        generation.prepare(frame: UIImage(), caption: "First")
        let id = try XCTUnwrap(generation.request?.id)
        generation.present(requestID: id, supported: false)
        generation.present(requestID: id, supported: true)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)
    }

    func testRetryAfterMissedPresentationIgnoresOldCallbacks() throws {
        var generation = CaptionGeneration()
        let frame = UIImage()
        let first = try present(&generation, frame: frame, caption: "First")
        generation.prepare(frame: frame, caption: "Second")
        let second = try XCTUnwrap(generation.request?.id)
        XCTAssertNotEqual(first, second)
        generation.present(requestID: first, supported: true)
        XCTAssertFalse(generation.isPresentingPlayground)
        generation.present(requestID: second, supported: true)
        generation.sheetDidClose(requestID: first)
        generation.cancel(requestID: first)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("Stale result".utf8).write(to: url)
        try generation.receive(temporaryFile: url, requestID: first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(generation.isPresentingPlayground)
        XCTAssertEqual(generation.request?.id, second)
        XCTAssertEqual(generation.request?.prompt, "Second")
        XCTAssertNil(generation.generated)
    }

    @discardableResult
    private func present(_ generation: inout CaptionGeneration, frame: UIImage, caption: String) throws -> UUID {
        generation.prepare(frame: frame, caption: caption)
        let id = try XCTUnwrap(generation.request?.id)
        XCTAssertFalse(generation.isPresentingPlayground)
        generation.present(requestID: id, supported: true)
        XCTAssertTrue(generation.isPresentingPlayground)
        return id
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
        let first = try present(&generation, frame: frame, caption: "Hello")
        generation.sheetDidClose(requestID: first)
        XCTAssertFalse(generation.isPresentingPlayground)
        try generation.receive(temporaryFile: url, requestID: first)
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.isPresentingPlayground)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let accepted = try XCTUnwrap(generation.generated)
        XCTAssertNotNil(accepted.pngData())
        XCTAssertTrue(generation.showGenerated)

        generation.showGenerated = false
        let second = try present(&generation, frame: frame, caption: "Another version")
        generation.cancel(requestID: second)
        XCTAssertFalse(generation.showGenerated)
        XCTAssertTrue(generation.generated === accepted)

        let third = try present(&generation, frame: frame, caption: "Try again")
        try Data("Unreadable image".utf8).write(to: url)
        XCTAssertThrowsError(try generation.receive(temporaryFile: url, requestID: third))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(generation.request)
        XCTAssertFalse(generation.showGenerated)
        XCTAssertTrue(generation.generated === accepted)
    }
}
