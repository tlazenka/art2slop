import Foundation

/// Positions are fractions of the picture, independent of preview size and scale.
struct CaptionPlacement: Equatable, Sendable {
    var center = CGPoint(x: 0.5, y: 0.22)
    /// Until the tip is dragged, it follows the bubble's lower edge.
    var arrowTarget: CGPoint?

    func moved(to point: CGPoint, in size: CGSize) -> Self {
        guard let position = Self.fraction(point, in: size) else { return self }
        var result = self
        result.center = position
        return result
    }

    func moved(by delta: CGSize, in size: CGSize) -> Self {
        let point = CGPoint(x: center.x * size.width + delta.width, y: center.y * size.height + delta.height)
        return moved(to: point, in: size)
    }

    func pointing(at point: CGPoint, in size: CGSize) -> Self {
        guard let position = Self.fraction(point, in: size) else { return self }
        var result = self
        result.arrowTarget = position
        return result
    }

    private static func fraction(_ point: CGPoint, in size: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              point.x.isFinite, point.y.isFinite else { return nil }
        return CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
    }

    func origin(for bubble: CGSize, in bounds: CGRect) -> CGPoint {
        let x = bounds.width * center.x - bubble.width / 2
        let y = bounds.height * center.y - bubble.height / 2
        return CGPoint(x: bounds.minX + max(0, min(x, bounds.width - bubble.width)),
                       y: bounds.minY + max(0, min(y, bounds.height - bubble.height)))
    }

    func tip(for bubble: CGRect, in size: CGSize, unit: CGFloat, translation: CGSize = .zero) -> CGPoint {
        let start = arrowTarget.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            ?? CGPoint(x: bubble.minX + 13 * unit, y: bubble.maxY + 11 * unit)
        return CGPoint(x: min(size.width, max(0, start.x + translation.width)),
                       y: min(size.height, max(0, start.y + translation.height)))
    }
}

/// The base overlaps the rounded bubble slightly so there is no hairline gap.
/// When the bubble covers the target, keep the pin but draw no tail over the text.
struct CaptionTail {
    let start: CGPoint
    let end: CGPoint
    let tip: CGPoint

    // Curve one edge inward without tapering long arrows to a hairline too soon.
    var control: CGPoint {
        CGPoint(x: (start.x + end.x + 2 * tip.x) / 4,
                y: (start.y + end.y + 2 * tip.y) / 4)
    }

    init?(bubble: CGRect, tip: CGPoint, unit: CGFloat) {
        let dx = abs(tip.x - bubble.midX) - bubble.width / 2
        let dy = abs(tip.y - bubble.midY) - bubble.height / 2
        guard !bubble.isEmpty, unit > 0, max(dx, dy) > 0 else { return nil }
        self.tip = tip
        let side = dx > dy
        let length = side ? bubble.height : bubble.width
        let halfBase = min(8 * unit, length * 0.18)
        let margin = min(length / 2, 16 * unit + halfBase)
        let inset = min(3 * unit, min(bubble.width, bubble.height) / 2)
        if side {
            let x = tip.x < bubble.midX ? bubble.minX + inset : bubble.maxX - inset
            let y = min(bubble.maxY - margin, max(bubble.minY + margin, tip.y))
            start = CGPoint(x: x, y: y - halfBase)
            end = CGPoint(x: x, y: y + halfBase)
        } else {
            let x = min(bubble.maxX - margin, max(bubble.minX + margin, tip.x))
            let y = tip.y < bubble.midY ? bubble.minY + inset : bubble.maxY - inset
            start = CGPoint(x: x - halfBase, y: y)
            end = CGPoint(x: x + halfBase, y: y)
        }
    }
}
