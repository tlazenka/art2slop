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

private struct CaptionOverlay: View {
    let caption: FrameCaption
    let move: ((CaptionPlacement) -> Void)?
    @GestureState private var translation = CGSize.zero

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let unit = min(size.width, size.height * 1.5) / 360
            let placement = caption.placement
            ZStack {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { point in move?(placement.moved(to: point, in: size)) }
                BubbleLayout(placement: placement.moved(by: translation, in: size), margin: 8 * unit) {
                    bubble(unit: unit)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("picture"))
                            .updating($translation) { value, delta, _ in delta = value.translation }
                            .onEnded { move?(placement.moved(by: $0.translation, in: size)) })
                }
            }
            .coordinateSpace(name: "picture")
        }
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
            .overlay(alignment: .bottomLeading) {
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: 18 * unit, y: 0))
                    path.addQuadCurve(to: CGPoint(x: 0, y: 13 * unit),
                                      control: CGPoint(x: 14 * unit, y: 9 * unit))
                    path.addQuadCurve(to: .zero, control: CGPoint(x: 5 * unit, y: 5 * unit))
                }
                .fill(caption.fill)
                .frame(width: 18 * unit, height: 13 * unit)
                .offset(x: 13 * unit, y: 11 * unit)
            }
            .padding(.bottom, 11 * unit)
            .compositingGroup()
            .shadow(color: .black.opacity(0.28), radius: 3 * unit, y: 2 * unit)
    }
}

/// Measure the complete bubble, including its tail, before clamping to the frame.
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
