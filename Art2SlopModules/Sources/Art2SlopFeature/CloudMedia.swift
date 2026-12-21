import CryptoKit
import Foundation
import Art2SlopCore

/// The complete wire representation. File URLs, local IDs and the media
/// itself never leave the library.
struct CloudMediaRecord: Codable, Sendable, Equatable {
    let contentHash: String
    let title: String
    let seriesName: String?
    let season: Int?
    let episode: Int?
    let transcript: CloudMediaTranscript?
}

struct CloudMediaTranscript: Codable, Sendable, Equatable {
    struct Segment: Codable, Sendable, Equatable {
        let startMs: Int64
        let endMs: Int64
        let text: String
    }

    let locale: String
    let engine: String
    let segments: [Segment]

    /// Treat incomplete responses or unsupported transcript formats as a miss.
    var local: TelevisionTranscript? {
        guard let engine = TranscriptEngine(rawValue: engine),
              (2...35).contains(locale.count), !locale.contains("\0"), !segments.isEmpty,
              segments.allSatisfy({
                  $0.startMs >= 0 && $0.endMs >= $0.startMs && !$0.text.contains("\0") &&
                      !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return nil }
        return TelevisionTranscript(locale: locale, engine: engine, segments: segments.map {
            TranscriptSegment(startMilliseconds: $0.startMs, endMilliseconds: $0.endMs, text: $0.text)
        })
    }
}

protocol CloudMediaSyncing: Sendable {
    var isCloudEnabled: Bool { get async }
    func lookupTranscript(contentHash: String) async -> CloudMediaTranscript?
    func uploadMedia(_ record: CloudMediaRecord) async throws
}

/// One exchange per content queue. Hashing is isolated from the main actor,
/// and the transport owns consent, authentication and request cancellation.
actor CloudMediaExchange {
    enum UploadError: LocalizedError {
        case transcriptTooLarge

        var errorDescription: String? {
            "A transcript exceeded the upload limit. The full copy remains on this device."
        }
    }

    private let client: @MainActor @Sendable () -> (any CloudMediaSyncing)?
    private var hashes: [URL: (version: FileVersion, digest: String)] = [:]
    private var knownTranscripts = Set<String>()
    /// Successful revisions for this connection. Failures retry on the next
    /// indexing pass. Reconnecting always replays the local manifest.
    private var uploaded: [String: [SQLValue]] = [:]

    init(client: @escaping @MainActor @Sendable () -> (any CloudMediaSyncing)?) {
        self.client = client
    }

    var isEnabled: Bool {
        get async { await client()?.isCloudEnabled == true }
    }

    func lookup(_ item: PendingTranscription, in library: TelevisionContentLibrary) async -> TelevisionTranscript? {
        guard let client = await client(), await client.isCloudEnabled, !Task.isCancelled,
              let url = file(item.relativePath, in: library), let version = FileVersion(url),
              let digest = try? digest(of: url, version: version),
              !Task.isCancelled, await client.isCloudEnabled,
              let result = await client.lookupTranscript(contentHash: digest),
              !Task.isCancelled, await client.isCloudEnabled, FileVersion(url) == version,
              let transcript = result.local
        else { return nil }
        knownTranscripts.insert(digest)
        return transcript
    }

    /// Each upload includes at most one transcript. One unreadable or
    /// rejected file must not prevent later files from being synchronized.
    func upload(_ library: TelevisionContentLibrary, mediaID: String? = nil, reconnect: Bool = false) async throws {
        guard let client = await client(), await client.isCloudEnabled else { return }
        if reconnect {
            uploaded.removeAll()
            knownTranscripts.removeAll()
        }
        let manifest = try await library.store.fetch(.cloudMedia, ["media_id": mediaID.map(SQLValue.text) ?? .null])
        var failure: Error?
        for index in manifest.rows.indices {
            try Task.checkCancellation()
            let row = manifest.row(index)
            guard let id = row["media_id"].string, let path = row["relative_path"].string,
                  let title = row["title"].string, uploaded[id] != manifest.rows[index],
                  let url = file(path, in: library), let version = FileVersion(url),
                  version.size == row["file_size_bytes"].int64,
                  let modified = row["content_modified_us"].int64,
                  abs(version.modified.timeIntervalSince(dateFromUnixMicroseconds(modified))) <= 0.001
            else { continue }
            guard await client.isCloudEnabled else { return }
            do {
                let hash = try digest(of: url, version: version)
                var transcript: CloudMediaTranscript?
                // A download or an earlier upload for identical bytes already
                // supplied this transcript. Only the library link is needed.
                if !knownTranscripts.contains(hash),
                   let locale = row["locale"].string, let engine = row["engine"].string {
                    let lines = try await library.store.transcriptSegments(mediaID: id)
                    guard !lines.isEmpty else { continue }
                    transcript = CloudMediaTranscript(locale: locale, engine: engine, segments: lines.map {
                        .init(startMs: $0.startMilliseconds, endMs: $0.endMilliseconds, text: $0.text)
                    })
                }
                func record(_ transcript: CloudMediaTranscript?) -> CloudMediaRecord {
                    CloudMediaRecord(
                        contentHash: hash, title: title, seriesName: row["series_name"].string,
                        season: row["season_number"].int64.map(Int.init),
                        episode: row["episode_number"].int64.map(Int.init), transcript: transcript
                    )
                }
                var payload = record(transcript)
                if try JSONEncoder().encode(payload).count > 4 * 1024 * 1024 {
                    payload = record(nil)
                    failure = UploadError.transcriptTooLarge
                }
                try Task.checkCancellation()
                guard FileVersion(url) == version, await client.isCloudEnabled else { continue }
                try await client.uploadMedia(payload)
                if payload.transcript != nil { knownTranscripts.insert(hash) }
                uploaded[id] = manifest.rows[index]
            } catch {
                try Task.checkCancellation()
                failure = error
            }
        }
        if let failure { throw failure }
    }

    private func file(_ path: String, in library: TelevisionContentLibrary) -> URL? {
        let root = library.documentsDirectory.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        return url.path.hasPrefix(root.path + "/") ? url : nil
    }

    private struct FileVersion: Equatable {
        let size: Int64
        let modified: Date
        let inode: UInt64

        init?(_ url: URL) {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                  values[.type] as? FileAttributeType == .typeRegular,
                  let size = values[.size] as? NSNumber, size.int64Value > 0,
                  let modified = values[.modificationDate] as? Date,
                  let inode = values[.systemFileNumber] as? NSNumber else { return nil }
            self.size = size.int64Value
            self.modified = modified
            self.inode = inode.uint64Value
        }
    }

    /// Hash the full media bytes in bounded chunks. Names and timestamps
    /// are only local cache keys, never the content identifier.
    private func digest(of url: URL, version: FileVersion) throws -> String {
        if let cached = hashes[url], cached.version == version { return cached.digest }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty {
            try Task.checkCancellation()
            hash.update(data: part)
        }
        guard FileVersion(url) == version else { throw CocoaError(.fileReadUnknown) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        hashes[url] = (version, digest)
        return digest
    }
}
