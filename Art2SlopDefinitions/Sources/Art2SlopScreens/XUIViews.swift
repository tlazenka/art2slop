#if canImport(SwiftUI)
import SwiftUI

// The building blocks the generated screens in Generated/ compose. Written by
// hand: the x-ui file chooses the fields, labels and presentation, and these
// views decide how a row looks.

/// How a row lays out its image and labels.
public enum XUIRowLayout: Sendable {
    /// A thumbnail beside the labels, for a List.
    case row
    /// A large image above the labels, for a horizontal pager.
    case card
}

/// A row of an image and up to three labels: the generated screens show each
/// value this way.
public struct XUIRowView: View {
    let layout: XUIRowLayout
    let artwork: URL?
    let title: String?
    let subtitle: String?
    let caption: String?
    let showsArtwork: Bool

    public init(layout: XUIRowLayout, artwork: URL?, title: String?, subtitle: String?, caption: String?, showsArtwork: Bool = true) {
        self.layout = layout
        self.artwork = artwork
        self.title = title
        self.subtitle = subtitle
        self.caption = caption
        self.showsArtwork = showsArtwork
    }

    public var body: some View {
        switch layout {
        case .row:
            HStack(spacing: 12) {
                if showsArtwork {
                    XUIArtwork(url: artwork)
                        .frame(width: 96, height: 54)
                        .rowLayer(.artwork)
                }
                labels
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        case .card:
            VStack(alignment: .leading, spacing: 12) {
                if showsArtwork {
                    XUIArtwork(url: artwork)
                        .frame(maxWidth: .infinity)
                        .frame(height: 360)
                        .rowLayer(.artwork)
                }
                labels
            }
            .padding()
            .contentShape(Rectangle())
        }
    }

    var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .font(.headline)
                    .rowLayer(.title)
            }
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .rowLayer(.subtitle)
                    .foregroundStyle(.secondary)
            }
            if let caption {
                Text(caption)
                    .font(.caption)
                    .rowLayer(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// An image from a URL, with a placeholder while it loads or when there is none.
public struct XUIArtwork: View {
    let url: URL?

    public init(url: URL?) {
        self.url = url
    }

    public var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "tv")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Full-width pages of `content`, scrolled horizontally one at a time.
public struct XUIHorizontalPager<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let content: (Item) -> Content

    public init(_ items: [Item], @ViewBuilder content: @escaping (Item) -> Content) {
        self.items = items
        self.content = content
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    content(item)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
    }
}

/// What choosing a row does on a screen whose rows push nothing. The app
/// sets it with `.environment(\.xuiSelect, ...)`; without it, rows are not buttons.
public struct XUISelectAction {
    let handler: @MainActor (Any) -> Void

    public init(_ handler: @escaping @MainActor (Any) -> Void) {
        self.handler = handler
    }

    @MainActor
    public func callAsFunction(_ item: Any) {
        handler(item)
    }
}

private struct XUISelectActionKey: EnvironmentKey {
    static let defaultValue: XUISelectAction? = nil
}

private struct XUIToolbarItemKey: EnvironmentKey {
    static let defaultValue: AnyView? = nil
}

extension EnvironmentValues {
    public var xuiSelect: XUISelectAction? {
        get { self[XUISelectActionKey.self] }
        set { self[XUISelectActionKey.self] = newValue }
    }

    /// An optional app control shared by all screens in a generated navigation flow.
    public var xuiToolbarItem: AnyView? {
        get { self[XUIToolbarItemKey.self] }
        set { self[XUIToolbarItemKey.self] = newValue }
    }
}

struct XUIToolbar: ViewModifier {
    @Environment(\.xuiToolbarItem) private var item

    func body(content: Content) -> some View {
        content.toolbar {
            if let item {
                ToolbarItem(placement: .primaryAction) { item }
            }
        }
    }
}

/// A row that calls the environment's `xuiSelect` action with its value when
/// chosen.
public struct XUISelectable<Item, Content: View>: View {
    @Environment(\.xuiSelect) private var select
    let item: Item
    let content: Content

    public init(_ item: Item, @ViewBuilder content: () -> Content) {
        self.item = item
        self.content = content()
    }

    public var body: some View {
        if let select {
            Button {
                select(item)
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }
}
#endif
