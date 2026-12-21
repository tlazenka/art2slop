import Foundation
import Testing
@testable import ShareInbox
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func fixture(_ body: (SharedInbox) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(SharedInbox(container: root))
}

@Test func publishedJobPreservesOriginalBytesAndName() throws {
    try fixture { inbox in
        let data = Data("# Groceries\n- [ ] Milk".utf8)
        try inbox.stage(data: data, filename: "Groceries.md", typeIdentifier: "text/markdown")
        let consumer = try inbox.acquireConsumer()
        let entry = try #require(consumer.entries().first)
        let job = try consumer.job(at: entry)
        #expect(job.filename == "Groceries.md")
        #expect(try Data(contentsOf: job.file) == data)
        try consumer.complete(job)
        #expect(try consumer.entries().isEmpty)
    }
}

@Test func stagingIsNeverVisibleToConsumer() throws {
    try fixture { inbox in
        _ = try inbox.diagnostics()
        let partial = inbox.root.appendingPathComponent("ShareStaging/unfinished")
        try Data("partial".utf8).write(to: partial)
        let consumer = try inbox.acquireConsumer()
        #expect(try consumer.entries().isEmpty)
    }
}

@Test func stagedFileSurvivesProviderTemporaryURLRemoval() throws {
    try fixture { inbox in
        _ = try inbox.diagnostics()
        let source = inbox.root.appendingPathComponent("provider.tmp")
        try Data([1, 2, 3]).write(to: source)
        try inbox.stage(file: source, filename: "photo.tiff", typeIdentifier: "public.tiff")
        try FileManager.default.removeItem(at: source)
        let consumer = try inbox.acquireConsumer()
        let job = try consumer.job(at: #require(consumer.entries().first))
        #expect(try Data(contentsOf: job.file) == Data([1, 2, 3]))
    }
}

@Test func consumerLockExcludesOtherInstancesAndReleasesOnDeinit() throws {
    try fixture { inbox in
        do {
            let owner = try inbox.acquireConsumer()
            defer { withExtendedLifetime(owner) {} }
            #expect(throws: InboxError.self) { try SharedInbox(container: inbox.root).acquireConsumer() }
        }
        _ = try inbox.acquireConsumer()
    }
}

@Test func interruptedConsumerLeavesJobForRetry() throws {
    try fixture { inbox in
        try inbox.stage(data: Data("Retry me".utf8), filename: "note.txt", typeIdentifier: "public.plain-text")
        do {
            let consumer = try inbox.acquireConsumer()
            _ = try consumer.job(at: #require(consumer.entries().first))
            // No complete: equivalent to work failing before persistence succeeds.
        }
        let retried = try inbox.acquireConsumer()
        #expect(try retried.entries().count == 1)
    }
}

@Test func legacyFlatInboxFileRemainsReadable() throws {
    try fixture { inbox in
        _ = try inbox.diagnostics()
        let old = inbox.root.appendingPathComponent("PendingImports/\(UUID())--old-note.md")
        try Data("old".utf8).write(to: old)
        let consumer = try inbox.acquireConsumer()
        let job = try consumer.job(at: old)
        #expect(job.filename == "old-note.md")
        try consumer.complete(job)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }
}

@Test func invalidManifestCannotEscapeInbox() throws {
    try fixture { inbox in
        try inbox.stage(data: Data("body".utf8), filename: "note.txt", typeIdentifier: "text")
        let consumer = try inbox.acquireConsumer()
        let entry = try #require(consumer.entries().first)
        try Data(#"{"version":1,"filename":"../../secret.txt","typeIdentifier":"text"}"#.utf8)
            .write(to: entry.appendingPathComponent("manifest.json"))
        #expect(throws: InboxError.self) { try consumer.job(at: entry) }
        #expect(try consumer.entries().count == 1)
    }
}

@Test func sourceSymlinkIsRejected() throws {
    try fixture { inbox in
        _ = try inbox.diagnostics()
        let source = inbox.root.appendingPathComponent("original.txt")
        let link = inbox.root.appendingPathComponent("link.txt")
        try Data("secret".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: InboxError.self) { try inbox.stage(file: link, filename: "note.txt", typeIdentifier: "text") }
    }
}

@Test func unsupportedManifestVersionIsRetained() throws {
    try fixture { inbox in
        try inbox.stage(data: Data(), filename: "note.txt", typeIdentifier: "text")
        let consumer = try inbox.acquireConsumer()
        let entry = try #require(consumer.entries().first)
        try Data(#"{"version":99,"filename":"note.txt","typeIdentifier":"text"}"#.utf8)
            .write(to: entry.appendingPathComponent("manifest.json"))
        #expect(throws: InboxError.self) { try consumer.job(at: entry) }
        #expect(try consumer.entries().count == 1)
    }
}

@Test func diagnosticsChecksActualIOAndDoesNotQueueProbe() throws {
    try fixture { inbox in
        let diagnostic = try inbox.diagnostics()
        #expect(diagnostic.contains("readable and writable"))
        let entries = try inbox.acquireConsumer().entries()
        #expect(entries.isEmpty)
    }
}

@Test func inaccessibleDirectoryIsNotReportedAsEmpty() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let inbox = SharedInbox(container: file)
    #expect(throws: (any Error).self) { try inbox.diagnostics() }
    #expect(throws: (any Error).self) { try inbox.acquireConsumer() }
}

@Test func oversizedDataIsNotPublished() throws {
    try fixture { inbox in
        let data = Data(repeating: 0, count: SharedInbox.maximumBytes + 1)
        #expect(throws: InboxError.self) { try inbox.stage(data: data, filename: "large.bin", typeIdentifier: "data") }
        let entries = try inbox.acquireConsumer().entries()
        #expect(entries.isEmpty)
    }
}

@Test func filenamesAreSanitized() {
    #expect(SharedInbox.safeFilename("../../a.md") == "a.md")
    #expect(SharedInbox.safeFilename("folder\\b.txt") == "b.txt")
    #expect(SharedInbox.safeFilename("..") == "Shared File")
    #expect(SharedInbox.safeFilename(String(repeating: "x", count: 150) + ".md").hasSuffix(".md"))
    #expect(SharedInbox.safeFilename("a\u{0000}.txt") == "a.txt")
}

@Test func parallelProducersPublishIndependentJobs() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let inbox = SharedInbox(container: root)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<24 {
            group.addTask {
                try inbox.stage(data: Data("item \(index)".utf8), filename: "same.txt", typeIdentifier: "text")
            }
        }
        try await group.waitForAll()
    }
    let consumer = try inbox.acquireConsumer()
    let entries = try consumer.entries()
    #expect(entries.count == 24)
    for entry in entries { _ = try consumer.job(at: entry) }
}

#if os(macOS) || os(Linux)
@Test func processDeathReleasesConsumerLock() throws {
    try fixture { inbox in
        _ = try inbox.diagnostics()
        let path = inbox.root.appendingPathComponent("ShareInbox.lock").path
        // Only async-signal-safe C calls run in the child of this multithreaded test process.
        try path.withCString { name in
            let pid = fork()
            guard pid >= 0 else { throw POSIXError(.EIO) }
            if pid == 0 {
                let fd = open(name, O_CREAT | O_RDWR, 0o600)
                if fd < 0 || flock(fd, LOCK_EX | LOCK_NB) != 0 { _exit(1) }
                _exit(0) // No explicit unlock or close.
            }
            var status: Int32 = 0
            #expect(waitpid(pid, &status, 0) == pid)
            #expect(status == 0)
            _ = try inbox.acquireConsumer()
        }
    }
}

#endif

@Test func selectedDirectoryRequiresAnExistingDirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(throws: (any Error).self) { try SharedInbox.userSelectedDirectory(root) }
    try Data("not a directory".utf8).write(to: root)
    #expect(throws: InboxError.self) { try SharedInbox.userSelectedDirectory(root) }
}

@Test func selectedDirectoryRejectsRemoteURLsAndQueueSubfolders() throws {
    #expect(throws: InboxError.self) {
        try SharedInbox.userSelectedDirectory(#require(URL(string: "https://example.invalid/inbox")))
    }
    try fixture { inbox in
        _ = try inbox.diagnostics()
        for child in ["PendingImports", "ShareStaging"] {
            #expect(throws: InboxError.self) {
                try SharedInbox.userSelectedDirectory(inbox.root.appendingPathComponent(child))
            }
        }
    }
}

@Test func selectedDirectoryRejectsSymlinks() throws {
    try fixture { inbox in
        _ = try inbox.diagnostics()
        let link = inbox.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inbox.root)
        #expect(throws: InboxError.self) { try SharedInbox.userSelectedDirectory(link) }
    }
}

@Test func independentSelectedDirectoryClientsExchangeJobsWithoutAppGroup() throws {
    try fixture { inbox in
        try FileManager.default.createDirectory(at: inbox.root, withIntermediateDirectories: true)
        let producer = try SharedInbox.userSelectedDirectory(inbox.root)
        let receiver = try SharedInbox.userSelectedDirectory(inbox.root)
        try producer.stage(data: Data("My local list".utf8), filename: "list.txt", typeIdentifier: "public.plain-text")
        let consumer = try receiver.acquireConsumer()
        let job = try consumer.job(at: #require(consumer.entries().first))
        #expect(job.filename == "list.txt")
        #expect(try Data(contentsOf: job.file) == Data("My local list".utf8))
        try consumer.complete(job)
        #expect(try consumer.entries().isEmpty)
    }
}
