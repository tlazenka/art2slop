import SchemaCodegen
import SwiftUI
import Art2SlopScreens
import XUI

struct StudioCanvas: View {
    let screen: XUIScreen
    let document: XUIDocument
    let preview: XUIPreview
    @Binding var selection: Selection
    let playing: Bool
    let bindRule: ([String], XUIRowLayer) -> Bool

    @State private var zoom: CGFloat = 1
    @State private var pushedRow: Int?
    @State private var pageID: Int? = 0

    private var rows: [XUIPreviewRow] { preview.rows[screen.id] ?? [] }

    var body: some View {
        GeometryReader { bounds in
            let fit = min((bounds.size.width - 56) / 390, (bounds.size.height - 104) / 844, 1)
            let scale = max(fit, 0.35) * zoom
            ScrollView([.horizontal, .vertical]) {
                VStack(spacing: 10) {
                    HStack {
                        Text(screen.id).font(.system(.callout, design: .monospaced).weight(.semibold))
                        Spacer()
                        Text("390 × 844").foregroundStyle(.secondary)
                    }
                    .frame(width: 390 * scale)
                    phone
                        .frame(width: 390, height: 844)
                        .background(.background)
                        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 16, y: 6)
                        .scaleEffect(scale)
                        .frame(width: 390 * scale, height: 844 * scale)
                }
                .padding(.bottom, 48)
                .frame(minWidth: bounds.size.width, minHeight: bounds.size.height)
            }
            .background { grid }
            .overlay(alignment: .bottom) {
                HStack(spacing: 12) {
                    Button("Zoom out", systemImage: "minus") { zoom = max(0.5, zoom - 0.25) }
                        .labelStyle(.iconOnly)
                    Button("\(Int((scale * 100).rounded()))%") { zoom = 1 }
                        .monospacedDigit()
                        .help("Fit canvas")
                    Button("Zoom in", systemImage: "plus") { zoom = min(2, zoom + 0.25) }
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 7).padding(.horizontal, 14)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 12)
            }
        }
        .onChange(of: playing) { pushedRow = nil }
        .onChange(of: screen.destination) { pushedRow = nil }
        .onChange(of: pushedRow) { pageID = 0 }
    }

    private var grid: some View {
        Canvas { context, size in
            var dots = Path()
            for x in stride(from: CGFloat(0), to: size.width, by: 18) {
                for y in stride(from: CGFloat(0), to: size.height, by: 18) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color(.secondary.opacity(0.3)))
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    @ViewBuilder private var phone: some View {
        if playing, let index = pushedRow, rows.indices.contains(index),
           let next = document.screens.first(where: { $0.id == screen.destination?.screen }),
           let children = preview.destinations[screen.id], children.indices.contains(index) {
            page(next, title: rows[index].destinationTitle ?? next.title, items: children[index], pushed: true)
        } else {
            page(screen, title: screen.title, items: rows, pushed: false)
        }
    }

    private func page(_ page: XUIScreen, title: String, items: [XUIPreviewRow], pushed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if pushed {
                Button(screen.title, systemImage: "chevron.left") { pushedRow = nil }
                    .buttonStyle(.link).padding(.horizontal)
            }
            Text(title.isEmpty ? " " : title)
                .font(.system(size: 32, weight: .bold))
                .overlay { if !playing && selection == .screen { outline } }
                .onTapGesture { selection = .screen }
                .padding()
            if items.isEmpty {
                ContentUnavailableView("No sample rows", systemImage: "rectangle.stack")
            } else if page.presentation == .list {
                List(items) { item in
                    row(item, on: page)
                        .padding(.vertical, 5)
                }
                .listStyle(.plain)
            } else {
                XUIHorizontalPager(items) { item in
                    row(item, on: page)
                }
                .scrollPosition(id: $pageID)
                HStack(spacing: 10) {
                    ForEach(items) { item in
                        Button {
                            withAnimation { pageID = item.id }
                        } label: {
                            Circle().fill(item.id == (pageID ?? 0) ? Color.accentColor : .secondary.opacity(0.4))
                                .frame(width: 10, height: 10)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Page \(item.id + 1)")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 16)
    }

    private func row(_ item: XUIPreviewRow, on page: XUIScreen) -> some View {
        HStack {
            XUIRowView(layout: page.presentation == .list ? .row : .card,
                       artwork: item.artwork, title: item.title, subtitle: item.subtitle,
                       caption: item.caption, showsArtwork: page.row.artwork != nil)
                .overlayPreferenceValue(XUIRowBounds.self) { anchors in
                    if !playing { hitTargets(anchors) }
                }
            if page.destination != nil && page.presentation == .list {
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if playing, page.destination != nil { pushedRow = item.id }
        }
    }

    private func hitTargets(_ anchors: [XUIRowLayer: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            ForEach(XUIRowLayer.allCases, id: \.self) { layer in
                if let anchor = anchors[layer] {
                    let rect = proxy[anchor]
                    Color.clear
                        .overlay { if selection == .layer(layer) { outline } }
                        .contentShape(Rectangle())
                        .onTapGesture { selection = .layer(layer) }
                        .help("Edit \(layer.rawValue)")
                        .frame(width: rect.width, height: rect.height)
                        .dropDestination(for: String.self) { names, _ in bindRule(names, layer) }
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
    }

    private var outline: some View {
        RoundedRectangle(cornerRadius: 3)
            .stroke(Color.accentColor, lineWidth: 2)
            .padding(-3).allowsHitTesting(false)
    }
}
