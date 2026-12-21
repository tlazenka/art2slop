import Foundation
import XUI

/// Text as resolved in the SwiftUI preview, including rule results and fallbacks.
public struct FigRow: Sendable {
    public let title: String
    public let subtitle: String?
    public let caption: String?

    public init(title: String, subtitle: String? = nil, caption: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.caption = caption
    }
}

public enum FigWriter {
    /// One frame per screen, with editable child layers. Store the complete
    /// x-ui beside the canvas so even rules absent from the sample survive.
    public static func export(document: XUIDocument, rows: [String: [FigRow]]) throws -> Data {
        var canvas = KiwiCanvas()
        let root = canvas.add(.document, "Document")
        let page = canvas.add(.canvas, "art2slop", parent: root)
        for (index, screen) in document.screens.enumerated() {
            canvas.draw(screen, x: index * 454, parent: page, rows: rows[screen.id] ?? [])
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try FigArchive.zip([
            ("canvas.fig", try canvas.encode()),
            ("library.x-ui.json", try encoder.encode(document)),
        ])
    }
}

private extension KiwiCanvas {
    mutating func draw(_ screen: XUIScreen, x: Int, parent: Int, rows: [FigRow]) {
        let pager = screen.presentation == .horizontalPager
        let frame = add(.frame, "\(screen.id) · \(screen.presentation.rawValue)", parent: parent,
                        x: x, width: 390, height: 844, fill: 0xffffff, scroll: pager ? .horizontal : .vertical)
        let titleHeight = max(44, FigLabel.height(for: screen.title, size: 32, width: 358))
        add(.text, "Screen title", parent: frame, x: 16, y: 26, width: 358, height: titleHeight,
            fill: 0x17171c, text: screen.title, size: 32, bold: true)

        // Keep off-screen cards as sibling layers at their scroll positions.
        var top = titleHeight + 40
        for (index, row) in rows.enumerated() {
            let artwork = screen.row.artwork
            let left = pager || artwork == nil ? 0 : 108
            let labelWidth = 358 - left - (screen.destination == nil || pager ? 0 : 20)
            let labels = [
                FigLabel("Title", screen.row.title, row.title, size: 17, width: labelWidth),
                FigLabel("Subtitle", screen.row.subtitle, row.subtitle, size: 15, width: labelWidth),
                FigLabel("Caption", screen.row.caption, row.caption, size: 12, width: labelWidth),
            ].compactMap { $0 }
            let labelHeight = labels.reduce(0) { $0 + $1.height }
            let inset = pager && artwork != nil ? 372 : 0
            let height = max(artwork != nil && !pager ? 54 : 0, labelHeight + inset) + 24
            let item = add(.frame, "\(screen.entity) \(index + 1)", parent: frame,
                           x: 16 + (pager ? index * 390 : 0), y: top, width: 358, height: height)
            if let artwork {
                add(.rectangle, "Artwork · " + artwork, parent: item, y: pager ? 12 : (height - 54) / 2,
                    width: pager ? 358 : 96, height: pager ? 360 : 54, fill: 0xdce4f1, radius: 8)
            }
            var y = (height - labelHeight + inset) / 2
            for label in labels {
                add(.text, label.name, parent: item, x: left, y: y, width: labelWidth, height: label.height,
                    fill: label.size == 17 ? 0x17171c : 0x676774, text: label.text, size: label.size, bold: label.size == 17)
                y += label.height
            }
            if !pager {
                if let destination = screen.destination {
                    add(.text, "Push · " + destination.screen, parent: item, x: 344, y: height / 2 - 14,
                        width: 14, height: 28, fill: 0x92929c, text: "›", size: 22)
                }
                add(.rectangle, "Separator", parent: item, x: left, y: height - 1,
                    width: 358 - left, height: 1, fill: 0xe5e5ea)
                top += height
            }
        }
    }
}

private struct FigLabel {
    let name: String
    let text: String
    let size: Int
    let height: Int

    init?(_ role: String, _ source: XUIText?, _ text: String?, size: Int, width: Int) {
        guard let source, let text, !text.isEmpty else { return nil }
        let fallback = source.fallback?.field ?? source.fallback?.rule
        name = role + " · " + (source.field ?? source.rule ?? "") + (fallback.map { " → " + $0 } ?? "")
        self.text = text
        self.size = size
        height = Self.height(for: text, size: size, width: width)
    }

    static func height(for text: String, size: Int, width: Int) -> Int {
        // Approximate line wrapping without loading a font or requiring AppKit.
        let columns = width * 10 / (6 * size)
        let lines = text.components(separatedBy: "\n").reduce(0) { $0 + max(1, ($1.count + columns - 1) / columns) }
        return lines * (size + 5) + 2
    }
}
