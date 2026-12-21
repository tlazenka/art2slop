import Foundation
import ShareInbox
import UniformTypeIdentifiers

/// Copies shared videos and audio into the same atomic inbox used by the app's
/// importer. It has no database or application-lifecycle dependency, so the
/// share target and app tests can use the same adapter.
@MainActor
public enum TelevisionMediaShareIntake {
    public struct Report {
        public internal(set) var saved = 0
        public internal(set) var failures: [String] = []

        public var message: String {
            let summary: String
            if saved == 0 {
                summary = "Nothing was saved."
            } else {
                summary = "Saved \(saved) file\(saved == 1 ? "" : "s"). Open art2slop to add \(saved == 1 ? "it" : "them") to your library."
            }
            return failures.isEmpty ? summary : summary + "\n\nNot saved:\n" + failures.joined(separator: "\n")
        }
    }

    public static func receive(_ items: [NSExtensionItem]) async throws -> Report {
        try await receive(items, inbox: TelevisionShareConfiguration.inbox())
    }

    static func receive(_ items: [NSExtensionItem], inbox: SharedInbox) async throws -> Report {
        try Task.checkCancellation()
        _ = try inbox.diagnostics()
        var report = Report()
        for item in items {
            for provider in item.attachments ?? [] {
                do {
                    try Task.checkCancellation()
                    try await receive(provider, inbox: inbox)
                    report.saved += 1
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    report.failures.append(error.localizedDescription)
                }
            }
        }
        if report.saved == 0 && report.failures.isEmpty {
            report.failures.append("No video or audio files were supplied. Share a video or audio file, such as an MP4, MOV, M4A, or MP3 file.")
        }
        return report
    }

    /// Representations that name only a media category. A specific type, such
    /// as MPEG-4 or QuickTime movie, identifies the file format more reliably.
    nonisolated private static let genericTypes: [UTType] = [.audiovisualContent, .movie, .video, .audio]

    private static func receive(_ provider: NSItemProvider, inbox: SharedInbox) async throws {
        let suggestedName = provider.suggestedName
        // Prefer a media representation to a URL representation of the same
        // attachment. A host may otherwise provide an opaque temporary filename.
        let declared = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            .filter { TelevisionMediaKind(type: $0) != nil }
        let mediaType: UTType? = declared.first(where: { !genericTypes.contains($0) && $0.preferredFilenameExtension != nil })
            ?? declared.first(where: { !genericTypes.contains($0) })
            ?? declared.first
            ?? genericTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) })

        if let mediaType {
            try await load { request in
                provider.loadFileRepresentation(forTypeIdentifier: mediaType.identifier) { url, error in
                    request.consume {
                        if let error { throw error }
                        guard let url else { throw IntakeError.missingFile }
                        // The provider deletes its temporary file when this
                        // callback returns. Coordinate, copy AND publish here.
                        try CoordinatedFileAccess.read(url) { readable in
                            try stageMedia(readable, originalFilename: url.lastPathComponent,
                                           suggestedName: suggestedName, declaredType: mediaType, inbox: inbox)
                        }
                    }
                }
            }
            return
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            try await load { request in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                    request.consume {
                        if let error { throw error }
                        guard let url = item as? URL, url.isFileURL else { throw IntakeError.missingFile }
                        try CoordinatedFileAccess.read(url) { readable in
                            // This URL names the original file. Preserve that
                            // filename rather than a host's generic share title.
                            try stageMedia(readable, originalFilename: url.lastPathComponent,
                                           suggestedName: nil, declaredType: nil, inbox: inbox)
                        }
                    }
                }
                // The legacy file-URL loader has no cancellable Progress.
                return nil
            }
            return
        }
        throw IntakeError.unsupportedMedia(suggestedName ?? "The shared item")
    }

    private static func load(_ start: (ProviderTransfer) -> Progress?) async throws {
        let request = ProviderTransfer()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard request.install(continuation) else { return }
                request.retain(start(request))
            }
        } onCancel: {
            request.cancel()
        }
    }

    nonisolated private static func stageMedia(
        _ file: URL,
        originalFilename: String,
        suggestedName: String?,
        declaredType: UTType?,
        inbox: SharedInbox
    ) throws {
        // A blank title says nothing; the representation's own name is better.
        let proposed = suggestedName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? originalFilename

        let fileExtension = (originalFilename as NSString).pathExtension
        let fileType = mediaType(forExtension: fileExtension)
        let suggestedExtension = (proposed as NSString).pathExtension
        let suggestedType = mediaType(forExtension: suggestedExtension)
        // A specific representation type is more reliable than its temporary
        // filename, which a provider may derive from suggestedName. A generic
        // representation or file URL, by contrast, must itself identify a
        // video or audio suffix.
        let type: UTType
        let mediaExtension: String
        if let declaredType, !genericTypes.contains(declaredType),
           let ext = declaredType.preferredFilenameExtension {
            type = declaredType
            if let fileType, fileType.conforms(to: declaredType) {
                mediaExtension = fileExtension
            } else if let suggestedType, suggestedType.conforms(to: declaredType) {
                mediaExtension = suggestedExtension
            } else {
                mediaExtension = ext
            }
        } else if let fileType {
            type = fileType
            mediaExtension = fileExtension
        } else if declaredType != nil, let suggestedType {
            type = suggestedType
            mediaExtension = suggestedExtension
        } else if declaredType == nil {
            throw IntakeError.unsupportedMedia(proposed)
        } else {
            throw IntakeError.unknownMediaFormat(proposed)
        }

        // Only remove a known media suffix. Dots in a series name or title
        // are part of its basename and must not be silently discarded.
        let stem = suggestedType == nil ? proposed : (proposed as NSString).deletingPathExtension
        let keepsSuggestedSuffix = suggestedType != nil
            && suggestedExtension.caseInsensitiveCompare(mediaExtension) == .orderedSame
        let filename = stem + "." + (keepsSuggestedSuffix ? suggestedExtension : mediaExtension)

        if let episode = TelevisionMediaFileName(filename: filename)?.episode {
            // An episode filename is the episode's identity in the library.
            // Publish it exactly, or report it so it can be renamed.
            guard SharedInbox.safeFilename(filename) == filename else { throw IntakeError.unsafeEpisodeName }
            guard !episode.seriesName.isEmpty else { throw IntakeError.missingSeriesName(filename) }
            try inbox.stage(file: file, filename: filename, typeIdentifier: type.identifier)
            return
        }
        // Any other name is just a title, such as IMG_0042 or a memo's name.
        let name = plainFilename(stem: stem, extension: keepsSuggestedSuffix ? suggestedExtension : mediaExtension,
                                 kind: TelevisionMediaKind(type: type) ?? .video)
        try inbox.stage(file: file, filename: name, typeIdentifier: type.identifier)
    }

    /// A visible, single-component filename of at most the inbox's 120
    /// characters. Separators become spaces rather than hyphens, so a plain
    /// title cannot turn into an episode name such as Show-S01E02.
    nonisolated static func plainFilename(stem: String, extension ext: String, kind: TelevisionMediaKind) -> String {
        var title = stem
        for separator in ["/", "\\", ":"] {
            title = title.replacingOccurrences(of: separator, with: " ")
        }
        let visible = title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        title = String(String.UnicodeScalarView(visible))
        // A leading dot would hide the file in Finder and Files.
        while let first = title.first, first == "." || first.isWhitespace {
            title.removeFirst()
        }
        // Leave room for the extension, and never end on the space where a
        // long title was cut.
        if ext.count <= 16 {
            title = String(title.prefix(119 - ext.count))
        }
        while let last = title.last, last.isWhitespace {
            title.removeLast()
        }
        if title.isEmpty { title = kind == .audio ? "Shared Audio" : "Shared Video" }
        return SharedInbox.safeFilename(title + "." + ext)
    }

    nonisolated private static func mediaType(forExtension ext: String) -> UTType? {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext), TelevisionMediaKind(type: type) != nil else {
            return nil
        }
        return type
    }

    private enum IntakeError: LocalizedError {
        case missingFile
        case unsupportedMedia(String)
        case unknownMediaFormat(String)
        case missingSeriesName(String)
        case unsafeEpisodeName

        var errorDescription: String? {
            switch self {
            case .missingFile:
                "The sharing app did not supply a readable video or audio file."
            case let .unsupportedMedia(name):
                "\(name) is not a video or audio file. Share a video or audio file, such as an MP4, MOV, M4A, or MP3 file."
            case let .unknownMediaFormat(name):
                "The format of \(name) could not be determined. Keep its original file extension and share it again."
            case let .missingSeriesName(name):
                "\(name) needs a series name before its episode code. Rename it like Series - S01E02.mp4 and share it again."
            case .unsafeEpisodeName:
                "An episode filename is kept exactly, so it needs at most 120 characters and no path separators or control characters, such as Series - S01E02.mp4."
            }
        }
    }
}

/// Bridges the provider's callback lifetime and cancellation without moving its
/// temporary URL outside that callback. A claimed copy finishes its atomic
/// publication; cancellation rejects callbacks that have not started consuming.
private final class ProviderTransfer: @unchecked Sendable {
    private enum Phase: Equatable { case waiting, consuming, finished }
    private let lock = NSLock()
    private var phase = Phase.waiting
    private var cancelled = false
    private var continuation: CheckedContinuation<Void, Error>?
    private var progress: Progress?

    func install(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
        lock.lock()
        let accepted = phase == .waiting
        if accepted { self.continuation = continuation }
        lock.unlock()
        if !accepted { continuation.resume(throwing: CancellationError()) }
        return accepted
    }

    func retain(_ progress: Progress?) {
        lock.lock()
        if phase != .finished { self.progress = progress }
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { progress?.cancel() }
    }

    func consume(_ operation: () throws -> Void) {
        lock.lock()
        guard phase == .waiting, continuation != nil else { lock.unlock(); return }
        phase = .consuming
        lock.unlock()
        let result = Result { try operation() }
        lock.lock()
        phase = .finished
        let completion = continuation
        continuation = nil
        let progress = self.progress
        self.progress = nil
        lock.unlock()
        withExtendedLifetime(progress) { completion?.resume(with: result) }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let progress = self.progress
        let completion: CheckedContinuation<Void, Error>?
        if phase == .waiting {
            phase = .finished
            completion = continuation
            continuation = nil
            self.progress = nil
        } else {
            completion = nil
        }
        lock.unlock()
        progress?.cancel()
        completion?.resume(throwing: CancellationError())
    }
}
