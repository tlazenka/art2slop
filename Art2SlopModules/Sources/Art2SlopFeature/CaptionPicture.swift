import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FrameCaption: Sendable {
    var transcript: CaptionTranscript
    var fontDescriptor: UIFontDescriptor?
    var size = 18.0
    var ink: Color = .black
    var fill: Color = .white
    var placement = CaptionPlacement()

    var message: String { transcript.selectedText }

    @MainActor
    func font(unit: CGFloat) -> Font {
        let points = max(1, size * unit)
        if let fontDescriptor {
            return Font(UIFont(descriptor: fontDescriptor, size: points))
        }
        return .system(size: points, weight: .semibold, design: .rounded)
    }
}

/// The preview and PNG use the same composition. ShareLink asks for the
/// bytes only on export. No copy of the frame is written to the library.
struct CaptionPicture: Transferable {
    let image: UIImage
    let caption: FrameCaption

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (picture: CaptionPicture) in
            try await picture.pngData()
        }
        .suggestedFileName("art2slop.png")
    }

    @MainActor
    func pngData() throws -> Data {
        let size = image.size
        let renderer = ImageRenderer(content: canvas().frame(width: size.width, height: size.height))
        renderer.scale = image.scale
        guard let data = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    @MainActor
    func canvas(move: ((CaptionPlacement) -> Void)? = nil) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .overlay {
                if !caption.message.isEmpty {
                    CaptionOverlay(caption: caption, move: move)
                }
            }
    }
}

/// Resolve the measured text bounds in the picture's coordinate space during
/// layout, including the single render pass used by ImageRenderer.
private struct BubbleBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct CaptionOverlay: View {
    let caption: FrameCaption
    let move: ((CaptionPlacement) -> Void)?
    @GestureState private var translation = CGSize.zero
    @GestureState private var arrowDrag = CGSize.zero

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let unit = min(size.width, size.height * 1.5) / 360
            let placement = caption.placement
            let preview = placement.moved(by: translation, in: size)
            ZStack {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { point in move?(placement.moved(to: point, in: size)) }
                BubbleLayout(placement: preview, margin: 8 * unit) {
                    bubble(unit: unit)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("picture"))
                            .updating($translation) { value, delta, _ in delta = value.translation }
                            .onEnded { move?(placement.moved(by: $0.translation, in: size)) })
                }
                .backgroundPreferenceValue(BubbleBounds.self) { anchor in
                    if let anchor {
                        let rect = proxy[anchor]
                        let tip = preview.tip(for: rect, in: size, unit: unit, translation: arrowDrag)
                        if let tail = CaptionTail(bubble: rect, tip: tip, unit: unit) {
                            Path { path in
                                path.move(to: tail.start)
                                path.addLine(to: tail.end)
                                path.addQuadCurve(to: tail.tip, control: tail.control)
                                path.closeSubpath()
                            }
                            .fill(caption.fill)
                            .allowsHitTesting(false)
                        }
                    }
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.28), radius: 3 * unit, y: 2 * unit)
                .overlayPreferenceValue(BubbleBounds.self) { anchor in
                    if let anchor, let move {
                        arrowTarget(for: proxy[anchor], placement: preview, size: size, unit: unit, move: move)
                    }
                }
            }
            .coordinateSpace(name: "picture")
        }
    }

    /// Drag the arrow itself without obscuring the face or snapping to the finger.
    private func arrowTarget(for rect: CGRect, placement: CaptionPlacement, size: CGSize, unit: CGFloat,
                             move: @escaping (CaptionPlacement) -> Void) -> some View {
        let tip = placement.tip(for: rect, in: size, unit: unit, translation: arrowDrag)
        let aim: (CGSize) -> Void = { delta in
            let point = placement.tip(for: rect, in: size, unit: unit, translation: delta)
            move(placement.pointing(at: point, in: size))
        }
        return Color.clear
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("picture"))
                .updating($arrowDrag) { value, delta, _ in delta = value.translation }
                .onEnded { aim($0.translation) })
            .accessibilityElement()
            .accessibilityLabel("Quote arrow")
            .accessibilityIdentifier("tv.caption.arrow")
            .accessibilityAction(named: "Move arrow left") { aim(CGSize(width: -4, height: 0)) }
            .accessibilityAction(named: "Move arrow right") { aim(CGSize(width: 4, height: 0)) }
            .accessibilityAction(named: "Move arrow up") { aim(CGSize(width: 0, height: -4)) }
            .accessibilityAction(named: "Move arrow down") { aim(CGSize(width: 0, height: 4)) }
            .position(tip)
    }

    @MainActor
    private func bubble(unit: CGFloat) -> some View {
        Text(verbatim: caption.message)
            .font(caption.font(unit: unit))
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.2)
            .foregroundStyle(caption.ink)
            .padding(.horizontal, 16 * unit)
            .padding(.vertical, 9 * unit)
            .frame(minWidth: 46 * unit)
            .background(caption.fill, in: RoundedRectangle(cornerRadius: 16 * unit))
            .accessibilityHidden(true)
            .anchorPreference(key: BubbleBounds.self, value: .bounds) { $0 }
            .padding(.bottom, 11 * unit)
    }
}

/// Reserve room for the default tail, even after pinning, so dragging its
/// endpoint never shifts the text.
private struct BubbleLayout: Layout {
    let placement: CaptionPlacement
    let margin: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        let safe = bounds.insetBy(dx: margin, dy: margin)
        let limit = ProposedViewSize(width: safe.width * 0.9, height: safe.height * 0.8)
        let origin = placement.origin(for: bubble.sizeThatFits(limit), in: safe)
        bubble.place(at: origin, anchor: .topLeading, proposal: limit)
    }
}
