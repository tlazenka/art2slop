import SwiftUI
import UIKit

/// A frame that a probe saved on this device. SwiftUI owns the load: a row that
/// leaves the hierarchy cancels it, and a newer URL is never replaced by an
/// older load. Only file URLs load; nothing comes from the network.
@MainActor
struct TelevisionArtworkView: View {
    let url: URL?
    @State private var image: UIImage?
    @State private var isUnavailable = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if isUnavailable {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Artwork unavailable")
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            image = nil
            isUnavailable = false
            guard let url else { return }
            let loaded = await TelevisionArtworkCache.shared.image(at: url)
            guard !Task.isCancelled else { return }
            image = loaded
            isUnavailable = loaded == nil
        }
    }
}

/// Decodes frames off the main actor and keeps recent ones in memory.
final class TelevisionArtworkCache: @unchecked Sendable {
    static let shared = TelevisionArtworkCache()
    // NSCache is safe to use from any thread.
    private let cache = NSCache<NSURL, UIImage>()

    func clear() { cache.removeAllObjects() }

    /// Nil for a URL that is not a file, or a file that is not an image.
    func image(at url: URL) async -> UIImage? {
        guard url.isFileURL else { return nil }
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let decoded = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)?.preparingForDisplay()
        }.value
        if let decoded, !Task.isCancelled { cache.setObject(decoded, forKey: url as NSURL) }
        return decoded
    }
}
