import Foundation
import XCTest
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import Art2SlopFeature

final class CaptionTranscriptTests: XCTestCase {
    func testMatchUsesItsOwnOccurrenceAndResetsAfterSelectingAcrossLines() {
        var transcript = CaptionTranscript(line: "Again!", precedingLines: ["🎬", "Again!"], followingLines: ["One more.", "Again!"])
        XCTAssertEqual(transcript.text, "🎬\nAgain!\nAgain!\nOne more.\nAgain!")
        XCTAssertEqual(transcript.selection.location, "🎬\nAgain!\n".utf16.count)
        XCTAssertEqual(transcript.selectedText, "Again!")

        transcript.select(NSRange(location: transcript.match.location, length: "Again!\nOne".utf16.count))
        XCTAssertEqual(transcript.selectedText, "Again!\nOne")
        transcript.reset()
        XCTAssertEqual(transcript.selection, transcript.match)
        XCTAssertEqual(transcript.selectedText, "Again!")
    }

    func testSelectsOriginalWordsIncludingAccentsAndPunctuation() {
        var transcript = CaptionTranscript(line: "Time for tea?", followingLines: ["🍵 Un café, s’il vous plaît."])
        let phrase = "café, s’il vous plaît."
        transcript.select((transcript.text as NSString).range(of: phrase))
        XCTAssertEqual(transcript.selectedText, phrase)
        transcript.select((transcript.text as NSString).range(of: "tea"))
        XCTAssertEqual(transcript.selectedText, "tea")
    }

    func testCollapsedWhitespaceInvalidAndSplitEmojiRangesKeepLastSelection() {
        var transcript = CaptionTranscript(line: "🚉 Train leaves.")
        transcript.select(NSRange(location: 3, length: 5))
        XCTAssertEqual(transcript.selectedText, "Train")
        for range in [
            NSRange(location: 0, length: 0), NSRange(location: 2, length: 1),
            NSRange(location: 1, length: 2), NSRange(location: NSNotFound, length: 1),
            NSRange(location: -1, length: 3), NSRange(location: 1, length: .max)
        ] {
            transcript.select(range)
            XCTAssertEqual(transcript.selectedText, "Train")
        }
    }

    #if canImport(UIKit)
    @MainActor
    func testSelectionDelegateOnlyAcceptsRangesFromTheDisplayedTranscript() {
        var transcript = CaptionTranscript(line: "Line one.", followingLines: ["Line two."])
        let binding = Binding(get: { transcript }, set: { transcript = $0 })
        let coordinator = CaptionTranscriptView(transcript: binding).makeCoordinator()
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.text = transcript.text
        view.selectedRange = (transcript.text as NSString).range(of: "Line two.")
        coordinator.textViewDidChangeSelection(view)
        XCTAssertEqual(transcript.selectedText, "Line two.")
        view.text = "Different text"
        view.selectedRange = NSRange(location: 0, length: 4)
        coordinator.textViewDidChangeSelection(view)
        XCTAssertEqual(transcript.selectedText, "Line two.")
    }
    #endif
}
