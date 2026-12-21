import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum InboxError: Error, LocalizedError, Sendable {
    case unavailable, busy, invalidFile, tooLarge, invalidDirectory

    public var errorDescription: String? {
        switch self {
        case .unavailable: "Shared storage is unavailable. Check App Group signing and permissions. Direct file import is still available."
        case .invalidDirectory: "Choose an existing inbox folder, not a file or its PendingImports/ShareStaging subfolders."
        case .busy: "Shared files are already being processed in another window or process."
        case .invalidFile: "The shared item is not a supported regular file, or its inbox manifest is invalid."
        case .tooLarge: "The shared file or its manifest exceeds this inbox's size limit."
        }
    }
}

/// Producers publish immutable jobs; one consumer holds an OS lock across its async work.
/// Atomic rename provides publication, not a power-loss/fsync durability guarantee.
public struct SharedInbox: Sendable {
    public static let groupID = "group.com.muttniks.earthquakes"
    public static let maximumBytes = 64 * 1024 * 1024
    // A large or unlimited payload policy must not permit an unbounded JSON read.
    static let maximumManifestBytes = 64 * 1024
    public let root: URL
    public let maximumFileBytes: Int?
    private var pending: URL { root.appendingPathComponent("PendingImports", isDirectory: true) }
    private var staging: URL { root.appendingPathComponent("ShareStaging", isDirectory: true) }

    /// A nil payload limit permits files of any size that the filesystem can copy.
    /// Producers and consumers for a given inbox should use the same policy.
    public init(container: URL, maximumFileBytes: Int? = SharedInbox.maximumBytes) {
        root = container
        self.maximumFileBytes = maximumFileBytes
    }

    /// Does not grant access: the platform picker must authorize this URL first.
    /// No App Group path is guessed and no fallback directory is silently created.
    public static func userSelectedDirectory(_ directory: URL) throws -> SharedInbox {
        guard directory.isFileURL,
              !["PendingImports", "ShareStaging"].contains(directory.lastPathComponent)
        else { throw InboxError.invalidDirectory }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw InboxError.invalidDirectory
        }
        return SharedInbox(container: directory)
    }


    #if canImport(Darwin)
    public static func applicationGroup(
        identifier: String = SharedInbox.groupID,
        maximumFileBytes: Int? = SharedInbox.maximumBytes
    ) throws -> SharedInbox {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw InboxError.unavailable
        }
        return SharedInbox(container: url, maximumFileBytes: maximumFileBytes)
    }
    #endif

    private func prepare() throws {
        for url in [root, pending, staging] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw InboxError.invalidFile }
        }
    }

    /// Probes actual I/O rather than treating a resolved URL as proof of access.
    public func diagnostics() throws -> String {
        try prepare()
        let probe = staging.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: probe) }
        let marker = Data("inbox-probe".utf8)
        try marker.write(to: probe, options: .atomic)
        guard try Data(contentsOf: probe) == marker else { throw InboxError.unavailable }
        return "Shared storage is readable and writable. Pending jobs: \(try pendingURLs().count)."
    }

    private struct Manifest: Codable {
        let version: Int
        let filename: String
        let typeIdentifier: String
    }

    public static func safeFilename(_ proposed: String) -> String {
        let name = proposed.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? "Shared File"
        let clean = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let result = String(String.UnicodeScalarView(clean))
        guard !result.isEmpty, result != ".", result != ".." else { return "Shared File" }
        guard result.count > 120 else { return result }
        let ext = (result as NSString).pathExtension
        if !ext.isEmpty, ext.count <= 16 {
            return String((result as NSString).deletingPathExtension.prefix(119 - ext.count)) + "." + ext
        }
        return String(result.prefix(120))
    }

    @discardableResult
    public func stage(data: Data, filename: String, typeIdentifier: String) throws -> UUID {
        try validateSize(data.count, maximumBytes: maximumFileBytes)
        return try publish(filename: filename, typeIdentifier: typeIdentifier) { destination in
            try data.write(to: destination, options: .atomic)
        }
    }

    @discardableResult
    public func stage(file: URL, filename: String, typeIdentifier: String) throws -> UUID {
        try validate(file, maximumBytes: maximumFileBytes)
        return try publish(filename: filename, typeIdentifier: typeIdentifier) { destination in
            try FileManager.default.copyItem(at: file, to: destination)
            try validate(destination, maximumBytes: maximumFileBytes)
        }
    }

    func publish(filename: String, typeIdentifier: String, write: (URL) throws -> Void) throws -> UUID {
        let manifest = Manifest(version: 1, filename: Self.safeFilename(filename), typeIdentifier: typeIdentifier)
        let manifestData = try JSONEncoder().encode(manifest)
        try validateSize(manifestData.count, maximumBytes: Self.maximumManifestBytes)
        try prepare()
        let id = UUID()
        let directory = staging.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Use a fixed payload name; the original name belongs in the manifest.
        try write(directory.appendingPathComponent("payload"))
        try manifestData.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        try FileManager.default.moveItem(at: directory, to: pending.appendingPathComponent(id.uuidString + ".share"))
        return id
    }

    private func validate(_ file: URL, maximumBytes: Int?) throws {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw InboxError.invalidFile }
        guard let size = values.fileSize else { throw InboxError.invalidFile }
        try validateSize(size, maximumBytes: maximumBytes)
    }

    private func validateSize(_ bytes: Int, maximumBytes: Int?) throws {
        guard bytes >= 0 else { throw InboxError.invalidFile }
        if let maximumBytes, bytes > maximumBytes { throw InboxError.tooLarge }
    }

    private func readManifest(at url: URL) throws -> Manifest {
        try validate(url, maximumBytes: Self.maximumManifestBytes)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        // Bound the actual read as well as the metadata check. A file changing
        // between those operations cannot turn an unlimited payload policy into
        // an unbounded allocation for the manifest.
        while let chunk = try file.read(upToCount: Self.maximumManifestBytes + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
            try validateSize(data.count, maximumBytes: Self.maximumManifestBytes)
        }
        return try JSONDecoder().decode(Manifest.self, from: data)
    }

    private func pendingURLs() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil,
                                                    options: [.skipsHiddenFiles]).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public struct Job: Sendable {
        public let file: URL
        public let filename: String
        fileprivate let entry: URL
    }

    /// The lock file is never unlinked: all processes must lock the same inode.
    /// Keep this lease alive until all awaited imports finish. Process exit releases it.
    public func acquireConsumer() throws -> Consumer {
        try prepare()
        let fd = open(root.appendingPathComponent("ShareInbox.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            _ = close(fd)
            if code == EWOULDBLOCK || code == EAGAIN { throw InboxError.busy }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return Consumer(inbox: self, descriptor: fd)
    }

    public final class Consumer: Sendable {
        private let inbox: SharedInbox
        private let descriptor: Int32
        fileprivate init(inbox: SharedInbox, descriptor: Int32) { self.inbox = inbox; self.descriptor = descriptor }
        deinit { _ = close(descriptor) }

        public func entries() throws -> [URL] { try inbox.pendingURLs() }

        public func job(at entry: URL) throws -> Job {
            guard entry.deletingLastPathComponent().standardizedFileURL == inbox.pending.standardizedFileURL else {
                throw InboxError.invalidFile
            }
            let values = try entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink != true else { throw InboxError.invalidFile }
            if entry.pathExtension == "share" {
                guard values.isDirectory == true else { throw InboxError.invalidFile }
                let manifestURL = entry.appendingPathComponent("manifest.json")
                let manifest = try inbox.readManifest(at: manifestURL)
                guard manifest.version == 1, manifest.filename == SharedInbox.safeFilename(manifest.filename) else {
                    throw InboxError.invalidFile
                }
                let file = entry.appendingPathComponent("payload")
                try inbox.validate(file, maximumBytes: inbox.maximumFileBytes)
                return Job(file: file, filename: manifest.filename, entry: entry)
            }
            // Older releases published UUID--filename directly into PendingImports.
            try inbox.validate(entry, maximumBytes: inbox.maximumFileBytes)
            let name = entry.lastPathComponent
            let parts = name.components(separatedBy: "--")
            let title = parts.count > 1 && UUID(uuidString: parts[0]) != nil ? parts.dropFirst().joined(separator: "--") : name
            return Job(file: entry, filename: title, entry: entry)
        }

        public func complete(_ job: Job) throws {
            guard job.entry.deletingLastPathComponent().standardizedFileURL == inbox.pending.standardizedFileURL else {
                throw InboxError.invalidFile
            }
            try FileManager.default.removeItem(at: job.entry)
        }
    }
}
