#if canImport(Darwin)
import Foundation

/// Reads a system-provided file URL while its coordinated, security-scoped access
/// is held. Copy provider-owned temporary files inside the synchronous closure;
/// returning a URL does not extend the provider's lifetime or this access grant.
public enum CoordinatedFileAccess {
    public static func read<T>(_ url: URL, _ read: (URL) throws -> T) throws -> T {
        guard url.isFileURL else { throw InboxError.invalidFile }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var result: Result<T, Error> = .failure(InboxError.invalidFile)
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &failure) { readable in
            result = Result { try read(readable) }
        }
        if let failure { throw failure }
        return try result.get()
    }
}
#endif
