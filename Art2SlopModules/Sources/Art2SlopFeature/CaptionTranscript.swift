import Foundation

/// The only editable part of a caption's wording is a contiguous range of
/// this transcript. UIKit reports selection offsets in UTF-16.
struct CaptionTranscript: Equatable, Sendable {
    let text: String
    let match: NSRange
    private(set) var selection: NSRange

    init(line: String, precedingLines: [String] = [], followingLines: [String] = []) {
        let prefix = precedingLines.isEmpty ? "" : precedingLines.joined(separator: "\n") + "\n"
        let suffix = followingLines.isEmpty ? "" : "\n" + followingLines.joined(separator: "\n")
        text = prefix + line + suffix
        // Repeated dialogue can occur on either side of the search hit.
        match = NSRange(location: prefix.utf16.count, length: line.utf16.count)
        selection = match
    }

    var selectedText: String { excerpt(selection) }

    mutating func select(_ range: NSRange) {
        // Losing focus or collapsing the handles must not erase the caption.
        guard range != selection, !excerpt(range).isEmpty else { return }
        selection = range
    }

    mutating func reset() { selection = match }

    private func excerpt(_ range: NSRange) -> String {
        guard range.location >= 0, range.location <= text.utf16.count,
              range.length > 0, range.length <= text.utf16.count - range.location,
              let indices = Range(range, in: text) else { return "" }
        return text[indices].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
