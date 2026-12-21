import Foundation
import Testing
@testable import ShareInbox

private func configuredInboxFixture(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try body(root)
}

/// Exercise file-size policy without constructing a movie-sized Data value.
private func makeSparseFile(at url: URL, byteCount: Int) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: Data([0x42])) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    try file.truncate(atOffset: UInt64(byteCount))
}

@Test func defaultFileLimitStillRejectsPayloadsAbove64MiB() throws {
    try configuredInboxFixture { root in
        let inbox = SharedInbox(container: root)
        #expect(inbox.maximumFileBytes == 64 * 1024 * 1024)
        let source = root.appendingPathComponent("large.mov")
        try makeSparseFile(at: source, byteCount: 64 * 1024 * 1024 + 1)

        #expect(throws: InboxError.self) {
            try inbox.stage(file: source, filename: "large.mov", typeIdentifier: "com.apple.quicktime-movie")
        }
        let consumer = try inbox.acquireConsumer()
        #expect(try consumer.entries().isEmpty)
    }
}

@Test func configuredFileLimitAppliesToBothProducersAndConsumers() throws {
    try configuredInboxFixture { root in
        let allowedBytes = SharedInbox.maximumBytes + 1
        let inbox = SharedInbox(container: root, maximumFileBytes: allowedBytes)
        let source = root.appendingPathComponent("episode.mov")
        try makeSparseFile(at: source, byteCount: allowedBytes)
        try inbox.stage(file: source, filename: "Show.S01E02.mov", typeIdentifier: "com.apple.quicktime-movie")

        // A client using the old default must not silently consume an oversized
        // job merely because a producer allowed it. The job remains retryable.
        do {
            let defaultConsumer = try SharedInbox(container: root).acquireConsumer()
            defer { withExtendedLifetime(defaultConsumer) {} }
            let entry = try #require(defaultConsumer.entries().first)
            #expect(throws: InboxError.self) { try defaultConsumer.job(at: entry) }
            #expect(try defaultConsumer.entries().count == 1)
        }

        let tooLarge = root.appendingPathComponent("too-large.mov")
        try makeSparseFile(at: tooLarge, byteCount: allowedBytes + 1)
        #expect(throws: InboxError.self) {
            try inbox.stage(file: tooLarge, filename: "too-large.mov", typeIdentifier: "com.apple.quicktime-movie")
        }

        let consumer = try inbox.acquireConsumer()
        let job = try consumer.job(at: #require(consumer.entries().first))
        #expect(job.filename == "Show.S01E02.mov")
        #expect(try job.file.resourceValues(forKeys: [.fileSizeKey]).fileSize == allowedBytes)
        try consumer.complete(job)
        #expect(try consumer.entries().isEmpty)
    }
}

@Test func unlimitedFilePolicyKeepsALargeCopyAfterProviderRemoval() throws {
    try configuredInboxFixture { root in
        let inbox = SharedInbox(container: root, maximumFileBytes: nil)
        let bytes = SharedInbox.maximumBytes + 1
        let source = root.appendingPathComponent("provider.mov")
        try makeSparseFile(at: source, byteCount: bytes)
        try inbox.stage(file: source, filename: "Show.S01E03.mov", typeIdentifier: "com.apple.quicktime-movie")
        try FileManager.default.removeItem(at: source)

        let consumer = try inbox.acquireConsumer()
        let job = try consumer.job(at: #require(consumer.entries().first))
        #expect(job.filename == "Show.S01E03.mov")
        #expect(try job.file.resourceValues(forKeys: [.fileSizeKey]).fileSize == bytes)
        let file = try FileHandle(forReadingFrom: job.file)
        defer { try? file.close() }
        #expect(try file.read(upToCount: 1) == Data([0x42]))
        try consumer.complete(job)
        #expect(try consumer.entries().isEmpty)
    }
}

@Test func separateInboxRootsKeepIndependentLimitsAndConsumerLocks() throws {
    try configuredInboxFixture { root in
        let restricted = SharedInbox(container: root.appendingPathComponent("documents"), maximumFileBytes: 3)
        let unlimited = SharedInbox(container: root.appendingPathComponent("movies"), maximumFileBytes: nil)
        try restricted.stage(data: Data([1, 2, 3]), filename: "small.txt", typeIdentifier: "public.plain-text")
        #expect(throws: InboxError.self) {
            try restricted.stage(data: Data([1, 2, 3, 4]), filename: "large.txt", typeIdentifier: "public.plain-text")
        }
        try unlimited.stage(data: Data([1, 2, 3, 4]), filename: "movie.mov", typeIdentifier: "com.apple.quicktime-movie")

        let firstConsumer = try restricted.acquireConsumer()
        defer { withExtendedLifetime(firstConsumer) {} }
        let secondConsumer = try unlimited.acquireConsumer()
        let first = try firstConsumer.job(at: #require(firstConsumer.entries().first))
        let second = try secondConsumer.job(at: #require(secondConsumer.entries().first))
        #expect(try Data(contentsOf: first.file) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: second.file) == Data([1, 2, 3, 4]))
        #expect(try firstConsumer.entries().count == 1)
        #expect(try secondConsumer.entries().count == 1)
        #expect(SharedInbox(container: root).maximumFileBytes == SharedInbox.maximumBytes)
    }
}

@Test func unlimitedPayloadsStillBoundManifestPublication() throws {
    try configuredInboxFixture { root in
        let inbox = SharedInbox(container: root, maximumFileBytes: nil)
        #expect(throws: InboxError.self) {
            try inbox.stage(
                data: Data([1]), filename: "movie.mov",
                typeIdentifier: String(repeating: "x", count: SharedInbox.maximumManifestBytes + 1)
            )
        }
        let consumer = try inbox.acquireConsumer()
        #expect(try consumer.entries().isEmpty)
    }
}

@Test func unlimitedPayloadsStillBoundManifestConsumptionAndRetainFailures() throws {
    try configuredInboxFixture { root in
        let inbox = SharedInbox(container: root, maximumFileBytes: nil)
        try inbox.stage(data: Data([1]), filename: "movie.mov", typeIdentifier: "com.apple.quicktime-movie")
        let consumer = try inbox.acquireConsumer()
        let entry = try #require(consumer.entries().first)
        let oversizedManifest: [String: Any] = [
            "version": 1,
            "filename": "movie.mov",
            "typeIdentifier": String(repeating: "x", count: SharedInbox.maximumManifestBytes + 1)
        ]
        try JSONSerialization.data(withJSONObject: oversizedManifest)
            .write(to: entry.appendingPathComponent("manifest.json"), options: .atomic)

        #expect(throws: InboxError.self) { try consumer.job(at: entry) }
        #expect(try consumer.entries().count == 1)
    }
}

private enum ExpectedCopyFailure: Error { case interrupted }

@Test func failedPayloadCopyRemovesStagingWithoutPublishingAJob() throws {
    try configuredInboxFixture { root in
        let inbox = SharedInbox(container: root, maximumFileBytes: nil)
        #expect(throws: ExpectedCopyFailure.self) {
            try inbox.publish(filename: "movie.mov", typeIdentifier: "com.apple.quicktime-movie") { destination in
                // Simulate a filesystem copy which writes some bytes, then fails.
                try Data([1, 2, 3]).write(to: destination)
                throw ExpectedCopyFailure.interrupted
            }
        }
        let consumer = try inbox.acquireConsumer()
        #expect(try consumer.entries().isEmpty)
        let staging = root.appendingPathComponent("ShareStaging")
        #expect(try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil).isEmpty)
    }
}
