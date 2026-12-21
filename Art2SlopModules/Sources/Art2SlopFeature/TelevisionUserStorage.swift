import Foundation

/// All four databases (including their journals) belong to one local user.
/// Documents and the share inbox are separate and survive sign-out.
struct TelevisionUserStorage: Sendable {
    private struct Session: Codable {
        var id: UUID?
        var signingOut = false
    }

    private let support: URL
    private let caches: URL
    private var session: Session
    private var marker: URL { support.appendingPathComponent("Art2SlopSession.json") }

    init(
        support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    ) throws {
        self.support = support
        self.caches = caches
        session = Session()
        do {
            session = try JSONDecoder().decode(Session.self, from: Data(contentsOf: marker))
        } catch CocoaError.fileReadNoSuchFile {
            // Existing installations use the original unsuffixed folders.
        }
    }

    var isSigningOut: Bool { session.signingOut }
    private var suffix: String { session.id.map { "-" + $0.uuidString } ?? "" }
    var directory: URL { support.appendingPathComponent("OfflineMuttniks" + suffix, isDirectory: true) }
    var artwork: URL { caches.appendingPathComponent("TelevisionArtwork" + suffix, isDirectory: true) }

    /// Persist intent before touching the Keychain or deleting any data. A
    /// relaunch must resume the reset before sync or indexing can start.
    mutating func beginSignOut() throws {
        guard !isSigningOut else { return }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try save(Session(id: session.id, signingOut: true))
    }

    mutating func finishSignOut() throws {
        guard isSigningOut else { return }
        for folder in [directory, artwork] {
            do { try FileManager.default.removeItem(at: folder) }
            catch CocoaError.fileNoSuchFile { continue }
        }
        // Never reuse a SwiftData/SQLite path still held by a retiring view.
        try save(Session(id: UUID()))
    }

    private mutating func save(_ next: Session) throws {
        try JSONEncoder().encode(next).write(to: marker, options: .atomic)
        session = next
    }
}
