import Foundation

/// Changes to a folder's entries: a file added to, removed from or renamed in
/// it. A file growing in place, as during a long copy, changes no entry; the
/// probe leaves such a file until it settles (`TelevisionProbePass`).
enum TelevisionFolderWatcher {
    /// One element per burst the system reports, newest kept, until the
    /// consumer stops iterating. Finishes at once if the folder cannot be opened.
    static func changes(in folder: URL) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else {
                continuation.finish()
                return
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .delete, .rename, .link],
                queue: .global(qos: .utility)
            )
            source.setEventHandler { continuation.yield(()) }
            source.setCancelHandler { close(descriptor) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }
}
