import Foundation

/// Store the bubble center as fractions of the picture, independent of the
/// player, screen scale, and the aspect ratio of a replacement image.
struct CaptionPlacement: Equatable, Sendable {
    var center = CGPoint(x: 0.5, y: 0.22)

    func moved(to point: CGPoint, in size: CGSize) -> Self {
        guard size.width > 0, size.height > 0 else { return self }
        return Self(center: CGPoint(x: min(1, max(0, point.x / size.width)),
                                    y: min(1, max(0, point.y / size.height))))
    }

    func moved(by delta: CGSize, in size: CGSize) -> Self {
        let point = CGPoint(x: center.x * size.width + delta.width, y: center.y * size.height + delta.height)
        return moved(to: point, in: size)
    }

    func origin(for bubble: CGSize, in bounds: CGRect) -> CGPoint {
        let x = bounds.width * center.x - bubble.width / 2
        let y = bounds.height * center.y - bubble.height / 2
        return CGPoint(x: bounds.minX + max(0, min(x, bounds.width - bubble.width)),
                       y: bounds.minY + max(0, min(y, bounds.height - bubble.height)))
    }
}
