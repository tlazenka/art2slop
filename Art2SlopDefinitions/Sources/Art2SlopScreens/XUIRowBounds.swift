#if canImport(SwiftUI)
import SwiftUI

/// Allow a design canvas to hit-test the actual SwiftUI row, including
/// multiline text, without duplicating its layout or adding gestures to the app.
public enum XUIRowLayer: String, CaseIterable {
    case artwork, title, subtitle, caption
}

public struct XUIRowBounds: PreferenceKey {
    public static var defaultValue: [XUIRowLayer: Anchor<CGRect>] { [:] }

    public static func reduce(value: inout [XUIRowLayer: Anchor<CGRect>],
                              nextValue: () -> [XUIRowLayer: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

extension View {
    func rowLayer(_ layer: XUIRowLayer) -> some View {
        anchorPreference(key: XUIRowBounds.self, value: .bounds) { [layer: $0] }
    }
}
#endif
