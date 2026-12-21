import Foundation
import XCTest
@testable import Art2SlopFeature

final class CloudCredentialsTests: XCTestCase {
    private let server = URL(string: "https://example.test")!
    private let user = UUID()
    private let vault = TestCloudVault()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func credentials(_ device: String = "first") -> CloudCredentials {
        CloudCredentials(directory: directory.appendingPathComponent(device), vault: vault)
    }

    func testConcurrentScenesShareIssuanceAndRelaunchUsesKeychain() async throws {
        let client = credentials()
        let issuer = TestTokenIssuer()
        let tokens = try await withThrowingTaskGroup(of: CloudToken.self) { group in
            for _ in 0..<32 {
                group.addTask { [server, user] in
                    try await client.token(server: server, localUserID: user, fetch: issuer.fetch)
                }
            }
            var result: [CloudToken] = []
            for try await token in group { result.append(token) }
            return result
        }
        let saved = try await credentials().token(server: server, localUserID: user, fetch: issuer.fetch)
        XCTAssertEqual(tokens, Array(repeating: saved, count: 32))
        let calls = await issuer.calls
        XCTAssertEqual(calls.count, 1)
        let metadata = try Data(contentsOf: directory.appendingPathComponent("first/installation.json"))
        XCTAssertFalse(String(decoding: metadata, as: UTF8.self).contains(saved.accessToken))
        XCTAssertFalse(String(describing: saved).contains(saved.accessToken))
    }

    func testRestoredInstallationGetsItsOwnCredentialAndSignOutStaysLocal() async throws {
        let issuer = TestTokenIssuer()
        let first = credentials()
        let second = credentials("restored")
        let original = try await first.token(server: server, localUserID: user, fetch: issuer.fetch)
        let before = try await second.cachedToken(server: server)
        XCTAssertNil(before)
        let restored = try await second.token(server: server, localUserID: user, fetch: issuer.fetch)
        XCTAssertEqual(restored.userID, original.userID)
        XCTAssertNotEqual(restored.installationID, original.installationID)
        XCTAssertNotEqual(restored.accessToken, original.accessToken)
        let retired = try await second.signOut(server: server)
        XCTAssertEqual(retired, restored)
        let retained = try await first.cachedToken(server: server)
        XCTAssertEqual(retained, original)
        let after = try await credentials("restored").token(server: server, localUserID: user, fetch: issuer.fetch)
        XCTAssertNotEqual(after.userID, original.userID)
        XCTAssertNotEqual(after.installationID, restored.installationID)
        let calls = await issuer.calls
        XCTAssertEqual(calls, [nil, original, nil])
    }

    func testIssuanceFailureAndMismatchedInstallationNeverPoisonRetries() async throws {
        let client = credentials()
        do {
            _ = try await client.token(server: server, localUserID: user) { _, _ in throw URLError(.timedOut) }
            XCTFail("Expected the original network error")
        } catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }
        do {
            _ = try await client.token(server: server, localUserID: user) { _, _ in
                CloudToken(accessToken: "wrong-device", userID: UUID(), installationID: UUID())
            }
            XCTFail("Expected rejection of the other installation")
        } catch CloudCredentialError.invalidCredential {}
        let saved = try await client.cachedToken(server: server)
        XCTAssertNil(saved)
        let issued = try await client.token(server: server, localUserID: user, fetch: TestTokenIssuer().fetch)
        let actual = try await credentials().cachedToken(server: server)
        XCTAssertEqual(actual, issued)
    }

    func testRecursiveAuthorizationCannotWaitOnItsOwnToken() async throws {
        let client = credentials()
        let issued = try await client.token(server: server, localUserID: user) { [server, user] id, _ in
            do {
                _ = try await client.token(server: server, localUserID: user) { _, _ in
                    XCTFail("Recursive enrollment must fail before fetching")
                    throw CancellationError()
                }
                XCTFail("The request unexpectedly authorized itself")
            } catch CloudCredentialError.anotherConnectionInProgress {}
            return CloudToken(accessToken: "valid", userID: UUID(), installationID: id)
        }
        XCTAssertEqual(issued.accessToken, "valid")
    }

    func testServerChangeCannotLeakBearerOrRestoreUnrelatedCredentials() async throws {
        let client = credentials()
        let issuer = TestTokenIssuer()
        let first = try await client.token(server: server, localUserID: user, fetch: issuer.fetch)
        let other = try XCTUnwrap(URL(string: "https://staging.example.test"))
        let second = try await client.token(server: other, localUserID: user, fetch: issuer.fetch)
        XCTAssertEqual(first.installationID, second.installationID)
        XCTAssertNotEqual(first.userID, second.userID)
        let calls = await issuer.calls
        XCTAssertEqual(calls, [nil, nil])
        let retired = try await client.signOut(server: other)
        XCTAssertEqual(retired, second, "Only the active endpoint may receive a revocation")
        XCTAssertTrue(vault.installations(server: server).isEmpty)
        XCTAssertTrue(vault.installations(server: other).isEmpty)
    }

    func testOfflineWipeForgetsThisInstallationEvenWithoutAnEndpoint() async throws {
        let issuer = TestTokenIssuer()
        let original = try await credentials("other-device").token(server: server, localUserID: user, fetch: issuer.fetch)
        let client = credentials()
        let current = try await client.token(server: server, localUserID: user, fetch: issuer.fetch)
        let retired = try await client.signOut(server: nil)
        XCTAssertNil(retired)
        XCTAssertEqual(vault.installations(server: server), [original.installationID])
        let fresh = try await credentials().token(server: server, localUserID: UUID(), fetch: issuer.fetch)
        XCTAssertNotEqual(fresh.userID, current.userID)
        XCTAssertNotEqual(fresh.installationID, current.installationID)
    }

    func testDeletionFailureRetainsTheIdentityNeededForRetry() async throws {
        let token = try await credentials().token(server: server, localUserID: user, fetch: TestTokenIssuer().fetch)
        vault.failNextDelete()
        do {
            _ = try await credentials().signOut(server: server)
            XCTFail("A failed Keychain deletion must stop reset")
        } catch CloudCredentialError.keychain {}
        let retired = try await credentials().signOut(server: server)
        XCTAssertEqual(retired, token)
        XCTAssertTrue(vault.installations(server: server).isEmpty)
    }

    func testSignOutDrainsAnUncooperativeFetchAndPreventsLatePublication() async throws {
        let client = credentials()
        let started = AsyncStream<Void>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let response = AsyncStream<Void>.makeStream()
        let task = Task { [server, user] in
            try await client.token(server: server, localUserID: user) { id, _ in
                // This detached operation intentionally ignores cancellation.
                let reply = Task.detached {
                    for await _ in response.stream { break }
                    return CloudToken(accessToken: "late", userID: UUID(), installationID: id)
                }
                started.continuation.yield()
                return await withTaskCancellationHandler {
                    await reply.value
                } onCancel: {
                    cancelled.continuation.yield()
                }
            }
        }
        for await _ in started.stream { break }
        let signingOut = Task { [server] in try await client.signOut(server: server) }
        for await _ in cancelled.stream { break }
        do {
            _ = try await client.token(server: server, localUserID: user) { _, _ in
                XCTFail("No second request while an old one is draining")
                throw CancellationError()
            }
            XCTFail("Sign-out is still in progress")
        } catch is CancellationError {}
        response.continuation.finish()
        let retired = try await signingOut.value
        XCTAssertNil(retired)
        do {
            _ = try await task.value
            XCTFail("The late response should be discarded")
        } catch is CancellationError {}
        let saved = try await client.cachedToken(server: server)
        XCTAssertNil(saved)
    }
}

private actor TestTokenIssuer {
    private(set) var calls: [CloudToken?] = []

    nonisolated var fetch: @Sendable (UUID, CloudToken?) async throws -> CloudToken {
        { id, prior in await self.issue(id, prior) }
    }

    private func issue(_ id: UUID, _ prior: CloudToken?) async -> CloudToken {
        calls.append(prior)
        await Task.yield()
        return CloudToken(accessToken: UUID().uuidString, userID: prior?.userID ?? UUID(), installationID: id)
    }
}

final class TestCloudVault: CloudCredentialVault, @unchecked Sendable {
    private var records: [URL: [UUID: CloudCredentialRecord]] = [:]
    private var failDeletion = false
    private let lock = NSLock()

    func installations(server: URL) -> [UUID] {
        lock.withLock { Array(records[server, default: [:]].keys) }
    }

    func read(server: URL, installationID: UUID) -> CloudCredentialRecord? {
        lock.withLock { records[server]?[installationID] }
    }

    func insert(_ record: CloudCredentialRecord, server: URL) {
        lock.withLock { records[server, default: [:]][record.token.installationID] = record }
    }

    func failNextDelete() {
        lock.withLock { failDeletion = true }
    }

    func deleteInstallation(_ id: UUID) throws {
        try lock.withLock {
            if failDeletion {
                failDeletion = false
                throw CloudCredentialError.keychain(-1)
            }
            for server in Array(records.keys) { records[server]?[id] = nil }
        }
    }
}
