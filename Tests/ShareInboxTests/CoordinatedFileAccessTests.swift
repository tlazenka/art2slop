#if canImport(Darwin)
import Foundation
import Testing
import ShareInbox

private enum ExpectedReadFailure: Error { case bodyFailed }

@Test func coordinatedReadAcceptsAnAlreadyAccessibleFileAndPropagatesBodyErrors() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let original = Data("Original bytes".utf8)
    try original.write(to: file)

    let bytes = try CoordinatedFileAccess.read(file) { try Data(contentsOf: $0) }
    #expect(bytes == original)
    #expect(throws: ExpectedReadFailure.self) {
        try CoordinatedFileAccess.read(file) { _ -> Void in throw ExpectedReadFailure.bodyFailed }
    }
    #expect(try CoordinatedFileAccess.read(file) { try Data(contentsOf: $0) } == original)
}

@Test func coordinatedReadRejectsRemoteURLsBeforeInvokingTheBody() throws {
    let url = try #require(URL(string: "https://example.invalid/movie.mov"))
    var called = false
    #expect(throws: InboxError.self) {
        try CoordinatedFileAccess.read(url) { _ in called = true }
    }
    #expect(!called)
}
#endif
