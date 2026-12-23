import Art2SlopSharing
import Foundation
import ShareInbox

struct TelevisionImportReport: Sendable {
    var imported: [String] = []
    var skipped: [String] = []
    var failures: [String] = []

    var hasResults: Bool {
        !imported.isEmpty || !skipped.isEmpty || !failures.isEmpty
    }

    var summary: String {
        guard hasResults else { return "No pending shared files" }
        return "\(imported.count) added · \(skipped.count) skipped · \(failures.count) failed"
    }

    var message: String {
        var sections: [String] = []
        if !imported.isEmpty {
            sections.append("Imported \(imported.count):\n" + imported.joined(separator: "\n"))
        }
        if !skipped.isEmpty {
            sections.append("Skipped — existing files kept:\n" + skipped.joined(separator: "\n"))
        }
        if !failures.isEmpty {
            sections.append("Could not import:\n" + failures.joined(separator: "\n"))
        }
        return sections.isEmpty ? "No shared files are waiting to import." : sections.joined(separator: "\n\n")
    }
}

/// One-based position in the current picker selection or shared inbox snapshot.
struct TelevisionImportProgress: Equatable, Sendable {
    let current: Int
    let total: Int

    typealias Update = @Sendable (TelevisionImportProgress) -> Void
}

protocol TelevisionImporting: Sendable {
    func importFiles(_ urls: [URL], progress: TelevisionImportProgress.Update) async -> TelevisionImportReport
    func processSharedFiles(progress: TelevisionImportProgress.Update) async -> TelevisionImportReport
}

/// Every ingress publishes into the existing iTunes/Finder Documents library.
/// There are no suspension points while copying/publishing a batch, so separate
/// picker, URL, and inbox requests cannot interleave within this owner.
///
/// A file named like an episode (see TelevisionMediaFileName) keeps the
/// episode rules: one file per series/season/episode, never renamed. Any other
/// video or audio file keeps its name, or the next free numbered name
/// ("Clip 2.mov") when a different file already uses it. An identical file
/// under that name is a duplicate.
actor TelevisionFileImporter: TelevisionImporting {
    private let documentsDirectory: URL?
    private let inboxProvider: @Sendable () throws -> SharedInbox
    private let copyFile: @Sendable (URL, URL) throws -> Void
    private let fileManager = FileManager.default

    init(
        documentsDirectory: URL?,
        inboxProvider: @escaping @Sendable () throws -> SharedInbox = { try TelevisionShareConfiguration.inbox() },
        copyFile: @escaping @Sendable (URL, URL) throws -> Void = { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        }
    ) {
        self.documentsDirectory = documentsDirectory?.standardizedFileURL
        self.inboxProvider = inboxProvider
        self.copyFile = copyFile
    }

    func importFiles(
        _ urls: [URL], progress: TelevisionImportProgress.Update = { _ in }
    ) async -> TelevisionImportReport {
        guard !urls.isEmpty, !Task.isCancelled else { return TelevisionImportReport() }
        var report = TelevisionImportReport()
        do {
            let directory = try prepareDocumentsDirectory()
            for (index, source) in urls.enumerated() {
                if Task.isCancelled { break }
                progress(.init(current: index + 1, total: urls.count))
                do {
                    let outcome = try importFile(source, filename: source.lastPathComponent, into: directory)
                    report.record(outcome)
                } catch is CancellationError {
                    break
                } catch {
                    report.failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                }
            }
        } catch {
            report.failures.append(error.localizedDescription)
        }
        return report
    }

    func processSharedFiles(progress: TelevisionImportProgress.Update = { _ in }) async -> TelevisionImportReport {
        var report = TelevisionImportReport()
        guard !Task.isCancelled else { return report }
        do {
            let directory = try prepareDocumentsDirectory()
            let consumer = try inboxProvider().acquireConsumer()
            // The consumer's OS lock also excludes other windows/processes.
            // Keep it through every import and acknowledgement, including failures.
            defer { withExtendedLifetime(consumer) {} }
            let entries = try consumer.entries()
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { break }
                progress(.init(current: index + 1, total: entries.count))
                let job: SharedInbox.Job
                do {
                    job = try consumer.job(at: entry)
                } catch is CancellationError {
                    break
                } catch {
                    report.failures.append("A shared item could not be read: \(error.localizedDescription)")
                    continue
                }
                do {
                    // Published jobs use a fixed payload path with no extension.
                    // The manifest's original filename determines media/episode identity.
                    let outcome = try importFile(job.file, filename: job.filename, into: directory)
                    report.record(outcome)
                    do {
                        try consumer.complete(job)
                    } catch {
                        report.failures.append("\(job.filename): the library file is ready, but the shared item could not be cleared. Process Shared Files again to retry.")
                    }
                } catch is CancellationError {
                    break
                } catch {
                    // Never acknowledge a failed copy or invalid input. Its source
                    // stays available in the inbox for a later retry or inspection.
                    report.failures.append("\(job.filename): \(error.localizedDescription)")
                }
            }
        } catch {
            report.failures.append("Shared files: \(error.localizedDescription)")
        }
        return report
    }

    private enum ImportFailure: LocalizedError {
        case unavailableDocuments
        case invalidDocuments
        case notARegularFile
        case notMedia
        case invalidFilename
        case missingSeriesName
        case blockedDestination(String)
        case noAvailableName(String)

        var errorDescription: String? {
            switch self {
            case .unavailableDocuments:
                return "Video storage is unavailable. Reopen art2slop and try again."
            case .invalidDocuments:
                return "The video library is not an accessible folder."
            case .notARegularFile:
                return "Choose a regular local video or audio file, not a folder or symbolic link."
            case .notMedia:
                return "Only video and audio files can be imported."
            case .invalidFilename:
                return "Use a filename without path separators or control characters."
            case .missingSeriesName:
                return "Add the series name before the episode code, as in Example Show - S01E02.mp4."
            case let .blockedDestination(filename):
                return "An item named \(filename) prevents importing this episode. The existing item was kept."
            case let .noAvailableName(filename):
                return "Every numbered name for \(filename) is already taken in the library."
            }
        }
    }

    fileprivate enum Outcome {
        case imported(String)
        case skipped(String)
    }

    private func prepareDocumentsDirectory() throws -> URL {
        guard let directory = documentsDirectory else { throw ImportFailure.unavailableDocuments }
        guard directory.isFileURL else { throw ImportFailure.invalidDocuments }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ImportFailure.invalidDocuments
        }
        return directory
    }

    private func importFile(_ source: URL, filename: String, into directory: URL) throws -> Outcome {
        guard source.isFileURL else { throw ImportFailure.notARegularFile }
        guard Self.isSingleFilename(filename) else { throw ImportFailure.invalidFilename }
        guard let media = TelevisionMediaFileName(filename: filename) else { throw ImportFailure.notMedia }
        guard let episode = media.episode else {
            return try importPlainFile(source, filename: filename, into: directory)
        }
        guard !episode.seriesName.isEmpty else { throw ImportFailure.missingSeriesName }
        return try importEpisode(source, filename: filename, episode: episode, into: directory)
    }

    private func importEpisode(
        _ source: URL,
        filename: String,
        episode: TelevisionEpisodeFileName,
        into directory: URL
    ) throws -> Outcome {
        try CoordinatedFileAccess.read(source) { coordinatedSource in
            // Check the supplied path as well: coordination must not turn a
            // symbolic-link input into an accepted regular target.
            try self.requireRegularFile(source)
            try self.requireRegularFile(coordinatedSource)
            if let kept = try self.existingEpisode(filename: filename, episode: episode, in: directory) {
                return .skipped(self.skipMessage(filename: filename, kept: kept))
            }

            let temporary = try self.makeStagingDirectory(in: directory)
            defer { try? self.fileManager.removeItem(at: temporary) }
            let payload = try self.stageCopy(of: coordinatedSource, in: temporary)

            // Finder/iTunes may have added a file while the copy was in progress.
            if let kept = try self.existingEpisode(filename: filename, episode: episode, in: directory) {
                return .skipped(self.skipMessage(filename: filename, kept: kept))
            }
            let destination = directory.appendingPathComponent(filename, isDirectory: false)
            do {
                // Staging is in the same directory tree, so publication is a
                // rename. moveItem fails rather than replacing an existing path.
                try self.fileManager.moveItem(at: payload, to: destination)
            } catch {
                if let kept = try self.existingEpisode(filename: filename, episode: episode, in: directory) {
                    return .skipped(self.skipMessage(filename: filename, kept: kept))
                }
                throw error
            }
            return .imported(filename)
        }
    }

    private func importPlainFile(_ source: URL, filename: String, into directory: URL) throws -> Outcome {
        try CoordinatedFileAccess.read(source) { coordinatedSource in
            // Check the supplied path as well: coordination must not turn a
            // symbolic-link input into an accepted regular target.
            try self.requireRegularFile(source)
            try self.requireRegularFile(coordinatedSource)
            // Compare before copying, so sharing the same file again (or
            // opening one of the library's own files) copies nothing.
            if let kept = try self.identicalFile(to: coordinatedSource, named: filename, in: directory) {
                return .skipped(self.duplicateMessage(filename: filename, kept: kept))
            }

            let temporary = try self.makeStagingDirectory(in: directory)
            defer { try? self.fileManager.removeItem(at: temporary) }
            let payload = try self.stageCopy(of: coordinatedSource, in: temporary)

            // Finder/iTunes may have added files while the copy was in
            // progress, so every name is checked again at publication.
            for number in 1...Self.maximumNumberedNames {
                let candidate = TelevisionMediaFileName.numbered(filename, number)
                // A numbered name must not turn a plain file into an episode.
                guard number == 1 || TelevisionMediaFileName(filename: candidate)?.episode == nil else { continue }
                let destination = directory.appendingPathComponent(candidate, isDirectory: false)
                if self.itemExists(at: destination) {
                    if try self.isIdenticalRegularFile(destination, to: payload) {
                        return .skipped(self.duplicateMessage(filename: filename, kept: candidate))
                    }
                    continue
                }
                do {
                    // moveItem fails rather than replacing an existing path.
                    try self.fileManager.moveItem(at: payload, to: destination)
                    return .imported(candidate)
                } catch {
                    guard self.itemExists(at: destination) else { throw error }
                    if try self.isIdenticalRegularFile(destination, to: payload) {
                        return .skipped(self.duplicateMessage(filename: filename, kept: candidate))
                    }
                }
            }
            throw ImportFailure.noAvailableName(filename)
        }
    }

    private static let maximumNumberedNames = 999

    /// The existing library file with this name, or one of its numbered
    /// names, that has exactly these bytes. The search stops at the first
    /// unused name, where a new copy would be published.
    private func identicalFile(to source: URL, named filename: String, in directory: URL) throws -> String? {
        for number in 1...Self.maximumNumberedNames {
            let candidate = TelevisionMediaFileName.numbered(filename, number)
            let existing = directory.appendingPathComponent(candidate, isDirectory: false)
            guard itemExists(at: existing) else { return nil }
            if try isIdenticalRegularFile(existing, to: source) { return candidate }
        }
        return nil
    }

    /// Unlike fileExists(atPath:), this also sees a symbolic link whose
    /// target is missing, so its name is never chosen for a new file.
    private func itemExists(at url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }

    private func isIdenticalRegularFile(_ existing: URL, to file: URL) throws -> Bool {
        // A folder or link with this name is not a duplicate; leave it alone.
        guard (try? requireRegularFile(existing)) != nil else { return false }
        if let left = try existing.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
           let right = try file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
           left.isEqual(right) {
            return true
        }
        let existingSize = try existing.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let fileSize = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let existingSize, existingSize == fileSize else { return false }
        return fileManager.contentsEqual(atPath: existing.path, andPath: file.path)
    }

    private func duplicateMessage(filename: String, kept: String) -> String {
        if filename == kept { return "\(filename): already in the library." }
        return "\(filename): already in the library as \(kept)."
    }

    /// Staging lives inside Documents, outside the scanned top level, so that
    /// publication is a rename on the same volume.
    private func makeStagingDirectory(in directory: URL) throws -> URL {
        let staging = directory.appendingPathComponent(".TelevisionImportStaging", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        let stagingValues = try staging.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard stagingValues.isDirectory == true, stagingValues.isSymbolicLink != true else {
            throw ImportFailure.invalidDocuments
        }
        let temporary = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
        return temporary
    }

    private func stageCopy(of source: URL, in temporary: URL) throws -> URL {
        let payload = temporary.appendingPathComponent("payload")
        // FileManager copies file bytes without loading a video into Data.
        // A failed or interrupted copy remains outside the scanned library.
        try copyFile(source, payload)
        try requireRegularFile(payload)
        try Task.checkCancellation()
        return payload
    }

    private func existingEpisode(
        filename: String,
        episode: TelevisionEpisodeFileName,
        in directory: URL
    ) throws -> String? {
        let destination = directory.appendingPathComponent(filename, isDirectory: false)
        if fileManager.fileExists(atPath: destination.path) {
            do {
                try requireRegularFile(destination)
            } catch {
                throw ImportFailure.blockedDestination(filename)
            }
            return destination.lastPathComponent
        }
        let files = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            guard FileManager.isMovieFilename(file.lastPathComponent),
                  (try? requireRegularFile(file)) != nil,
                  let existing = TelevisionEpisodeFileName(filename: file.lastPathComponent),
                  existing.seasonNumber == episode.seasonNumber,
                  existing.episodeNumber == episode.episodeNumber,
                  existing.seriesName.compare(episode.seriesName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            else { continue }
            return file.lastPathComponent
        }
        return nil
    }

    private func requireRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ImportFailure.notARegularFile
        }
    }

    private static func isSingleFilename(_ filename: String) -> Bool {
        !filename.isEmpty && filename != "." && filename != ".."
            && !filename.contains("/") && !filename.contains("\\")
            && !filename.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private func skipMessage(filename: String, kept: String) -> String {
        if filename == kept { return "\(filename): already in the library." }
        return "\(filename): this episode already exists as \(kept)."
    }
}

private extension TelevisionImportReport {
    mutating func record(_ outcome: TelevisionFileImporter.Outcome) {
        switch outcome {
        case let .imported(filename): imported.append(filename)
        case let .skipped(message): skipped.append(message)
        }
    }
}
