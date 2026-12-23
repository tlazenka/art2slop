import Foundation
import LocalAnalytics
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

final class TelevisionCloudTests: XCTestCase {
    private let suite = UUID().uuidString
    private let server = URL(string: "https://sync.example.test")!
    private let api = CloudProbe()
    private let vault = TestCloudVault()
    private var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent(suite) }
    private var credentials: CloudCredentials { CloudCredentials(directory: directory, vault: vault) }

    override func tearDownWithError() throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    private func model(log: LocalAnalytics? = nil, endpoint: URL? = nil) -> TelevisionCloud {
        TelevisionCloud(
            defaults: UserDefaults(suiteName: suite)!, server: endpoint ?? server,
            credentials: credentials, log: log, makeAPI: { [api] _ in api }, uploadLibrary: {}
        )
    }

    @MainActor
    func testRepeatedFollowValuesDoNotReverseTheSelectionOrInvalidateAReview() async throws {
        let client = model()
        XCTAssertFalse(client.setFollowing(false, for: "A"))
        XCTAssertFalse(client.setFollowing(true, for: "  "))
        XCTAssertTrue(client.setFollowing(true, for: " A "))
        await api.propose(revision: 5)
        client.connect()
        await client.waitForSync()
        let review = try XCTUnwrap(client.conflict)
        XCTAssertEqual(review.proposed.revision, 5)
        XCTAssertFalse(client.setFollowing(true, for: "A"))
        XCTAssertFalse(client.setFollowing(false, for: "B"))
        XCTAssertEqual(client.user.follows, ["A"])
        XCTAssertEqual(client.conflict?.id, review.id)
        client.disconnect()
        XCTAssertTrue(client.setFollowing(false, for: "A"))
        XCTAssertFalse(client.setFollowing(false, for: " A "))
        XCTAssertTrue(model().user.follows.isEmpty)
    }

    @MainActor
    func testOfflineEditsAndServerChangesNeverImplyConsent() async throws {
        let client = model()
        client.start()
        client.saveUsername(" new_reader ")
        XCTAssertTrue(client.setFollowing(true, for: "A"))
        XCTAssertTrue(client.setFollowing(true, for: "B"))
        XCTAssertTrue(client.setFollowing(false, for: "A"))
        let relaunched = model()
        XCTAssertEqual(relaunched.user, client.user)
        XCTAssertEqual(relaunched.user.follows, ["B"])
        XCTAssertEqual(relaunched.user.username, "new_reader")
        relaunched.eventsChanged()
        let transcript = await relaunched.lookupTranscript(contentHash: "never-sent")
        XCTAssertNil(transcript)
        let issued = await api.issued
        XCTAssertEqual(issued, 0)
        relaunched.connect()
        await relaunched.waitForSync()
        XCTAssertTrue(relaunched.isConnected)
        XCTAssertEqual(relaunched.recommendations.first?.seriesName, "C")
        let other = model(endpoint: URL(string: "https://another.example.test"))
        other.start()
        XCTAssertFalse(other.isEnabled)
        XCTAssertEqual(other.user.username, "new_reader")
        XCTAssertNil(other.user.revision)
    }

    @MainActor
    func testLegacyEmailIsDroppedWithoutResettingProfileOrUploadCursor() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        try await log.logTelevisionEvent(.appLaunch)
        try await log.logTelevisionEvent(.playPause)
        let id = UUID()
        let token = try await credentials.token(server: server, localUserID: id) { device, _ in
            CloudToken(accessToken: "existing", userID: UUID(), installationID: device)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let key = "TelevisionCloud.v1"
        let legacy = try JSONSerialization.data(withJSONObject: [
            "server": server.absoluteString, "enabled": false,
            "account": token.userID.uuidString, "installation": token.installationID.uuidString, "lastEvent": 1,
            "user": ["localUserID": id.uuidString, "email": "reader@example.test", "follows": ["A"], "revision": 7]
        ])
        defaults.set(legacy, forKey: key)
        let client = model(log: log)
        XCTAssertFalse(client.isEnabled)
        XCTAssertEqual(client.user.localUserID, id)
        XCTAssertEqual(client.user.follows, ["A"])
        XCTAssertNil(client.user.username)
        let rewritten = try XCTUnwrap(defaults.data(forKey: key))
        XCTAssertFalse(String(decoding: rewritten, as: UTF8.self).contains("reader@example.test"))
        client.connect()
        await client.waitForSync()
        let sent = await api.submitted
        XCTAssertEqual(sent.first?.0, CloudProfile(localUserID: id, username: nil, follows: ["A"], revision: 7))
        let batches = await api.batches
        XCTAssertEqual(batches, [[2]])
    }

    @MainActor
    func testDisconnectDuringUploadLeavesCursorAndKeychainIntact() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        for _ in 1...102 { try await log.logEvent("app_launch") }
        await api.holdNextBatch()
        let client = model(log: log)
        client.connect()
        for await _ in api.started.stream { break }
        XCTAssertTrue(client.isUploading)
        client.disconnect()
        XCTAssertFalse(client.isConnected)
        XCTAssertFalse(client.isUploading)
        XCTAssertTrue(client.recommendations.isEmpty)
        let saved = try await credentials.cachedToken(server: server)
        XCTAssertNotNil(saved)
        api.resume.continuation.finish()
        let retry = model(log: log)
        XCTAssertFalse(retry.isEnabled)
        retry.connect()
        await retry.waitForSync()
        try await log.logEvent("play_pause")
        retry.eventsChanged()
        await retry.waitForSync()
        let batches = await api.batches
        XCTAssertEqual(batches.map(\.count), [100, 100, 2, 1])
        XCTAssertEqual(batches[0], batches[1])
        XCTAssertEqual(batches.last, [103])
        let issued = await api.issued
        XCTAssertEqual(issued, 1)
        let relaunched = model(log: log)
        relaunched.start()
        await relaunched.waitForSync()
        XCTAssertTrue(relaunched.isConnected)
        let after = await api.batches
        XCTAssertEqual(after, batches)
        try await relaunched.signOut()
        await relaunched.waitForSync()
        let retired = try await credentials.cachedToken(server: server)
        let revoked = await api.revocations
        XCTAssertNil(retired)
        XCTAssertEqual(revoked, 1)
        XCTAssertFalse(relaunched.isEnabled)
        XCTAssertTrue(relaunched.recommendations.isEmpty)
        XCTAssertFalse(relaunched.hasCredential)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let preferences = try XCTUnwrap(defaults.data(forKey: "TelevisionCloud.v1"))
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: preferences) as? [String: Any])
        XCTAssertNil(state["account"])
        XCTAssertNil(state["installation"])
        XCTAssertEqual(state["lastEvent"] as? Int, 0)
    }

    @MainActor
    func testSignOutWithoutServerOrCredentialReplacesOfflineProfile() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        func offline() -> TelevisionCloud {
            TelevisionCloud(defaults: defaults, server: nil, credentials: credentials, log: nil,
                            makeAPI: { _ in XCTFail("Offline sign-out cannot start HTTP"); return CloudProbe() },
                            uploadLibrary: {})
        }
        let client = offline()
        client.saveUsername("old_reader")
        client.setFollowing(true, for: "A")
        let prior = client.user.localUserID
        try await client.signOut()
        XCTAssertNotEqual(client.user.localUserID, prior)
        XCTAssertNil(client.user.username)
        XCTAssertTrue(client.user.follows.isEmpty)
        XCTAssertEqual(offline().user, client.user)
        XCTAssertFalse(client.isEnabled)
    }

    @MainActor
    func testDisconnectPreservesProfileButOfflineSignOutClearsItWithoutRevoking() async throws {
        let client = model()
        client.saveUsername("old_reader")
        client.setFollowing(true, for: "A")
        client.connect()
        await client.waitForSync()
        let profile = client.user
        client.disconnect()
        XCTAssertEqual(client.user, profile)
        XCTAssertTrue(client.hasCredential)
        try await client.signOut()
        await client.waitForSync()
        let fresh = model()
        XCTAssertNotEqual(fresh.user.localUserID, profile.localUserID)
        XCTAssertNil(fresh.user.username)
        XCTAssertNil(fresh.user.revision)
        XCTAssertTrue(fresh.user.follows.isEmpty)
        XCTAssertTrue(vault.installations(server: server).isEmpty)
        let revocations = await api.revocations
        XCTAssertEqual(revocations, 0)
    }

    @MainActor
    func testSignOutWhileUploadingCannotRestoreTheOldAccount() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        try await log.logTelevisionEvent(.appLaunch)
        await api.holdNextBatch()
        let client = model(log: log)
        client.saveUsername("old_reader")
        let prior = client.user.localUserID
        client.connect()
        for await _ in api.started.stream { break }
        XCTAssertTrue(client.isUploading)
        try await client.signOut()
        api.resume.continuation.finish()
        await client.waitForSync()
        XCTAssertFalse(client.isUploading)
        XCTAssertFalse(client.isConnected)
        XCTAssertFalse(client.isSigningOut)
        XCTAssertNil(client.problem)
        XCTAssertTrue(client.recommendations.isEmpty)
        XCTAssertNotEqual(model().user.localUserID, prior)
        XCTAssertNil(model().user.username)
        let revoked = await api.revocations
        XCTAssertEqual(revoked, 1)
    }

    @MainActor
    func testConflictIsPreviewOnlyAndANewerRevisionNeedsAnotherDecision() async throws {
        let client = model()
        client.saveUsername("local.reader")
        client.setFollowing(true, for: "A")
        let original = client.user
        await api.propose(revision: 7)
        client.connect()
        await client.waitForSync()
        let first = try XCTUnwrap(client.conflict)
        XCTAssertEqual(first.proposed.revision, 7)
        XCTAssertEqual(client.user, original)
        XCTAssertFalse(client.isConnected)
        await api.propose(revision: 8)
        client.resolveConflict(.replaceLocal, reviewID: first.id)
        await client.waitForSync()
        let next = try XCTUnwrap(client.conflict)
        XCTAssertEqual(next.proposed.revision, 8)
        XCTAssertEqual(client.user, original)
        client.resolveConflict(.keepBoth, reviewID: next.id)
        await client.waitForSync()
        XCTAssertTrue(client.isConnected)
        XCTAssertNil(client.conflict)
        XCTAssertNotEqual(client.user.localUserID, original.localUserID)
        XCTAssertEqual(client.user.username, original.username)
        let requests = await api.submitted
        XCTAssertEqual(requests.map { $0.0.revision }, [nil, 7, 8])
        XCTAssertEqual(requests.map { $0.1 }, [nil, .merge, .duplicate])
    }

    @MainActor
    func testReviewShowsEveryFollowAndOnlyTheCurrentSheetCanDecide() async throws {
        let client = model()
        let local = ["A", "B", "C", "D", "E"]
        for name in local { client.setFollowing(true, for: name) }
        let proposed = local + ["F"]
        await api.propose(revision: 6, follows: proposed)
        client.connect()
        await client.waitForSync()
        let first = try XCTUnwrap(client.conflict)
        XCTAssertEqual(first.local.follows, local)
        XCTAssertNil(first.local.username)
        XCTAssertEqual(first.proposed.follows, proposed)
        XCTAssertEqual(first.proposed.username, "alice")

        client.resolveConflict(.workOffline, reviewID: first.id)
        XCTAssertFalse(client.isEnabled)
        XCTAssertNil(client.conflict)
        XCTAssertEqual(client.user, first.local)
        client.connect()
        await client.waitForSync()
        let current = try XCTUnwrap(client.conflict)
        XCTAssertEqual(current.proposed, first.proposed)
        XCTAssertNotEqual(current.id, first.id)
        client.resolveConflict(.keepBoth, reviewID: first.id)
        client.resolveConflict(.replaceLocal, reviewID: first.id)
        client.resolveConflict(.workOffline, reviewID: first.id)
        XCTAssertEqual(client.conflict?.id, current.id)
        XCTAssertTrue(client.isEnabled)
        XCTAssertEqual(client.user, first.local)
        let requests = await api.submitted
        XCTAssertEqual(requests.map { $0.1 }, [nil, nil])
    }

    @MainActor
    func testNewLocalEditInvalidatesPendingApproval() async throws {
        let client = model()
        client.setFollowing(true, for: "A")
        await api.propose(revision: 4)
        client.connect()
        await client.waitForSync()
        let review = try XCTUnwrap(client.conflict)
        client.resolveConflict(.replaceLocal, reviewID: review.id)
        client.setFollowing(true, for: "New")
        await client.waitForSync()
        XCTAssertEqual(client.user.follows, ["A", "New"])
        XCTAssertNotNil(client.conflict)
        let requests = await api.submitted
        XCTAssertEqual(requests.map { $0.1 }, [nil, nil])
        client.disconnect()
        XCTAssertNil(client.conflict)
        XCTAssertFalse(client.isEnabled)
    }

    @MainActor
    func testRecommendationsUseAllPendingHistoryAndRefreshOnlyForEpisodeActivity() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        let start = TrackingEvent.playEpisode(seriesName: "A", season: 1, episode: 1, origin: .manual)
        for _ in 0..<101 { try await log.logTelevisionEvent(start) }
        let client = model(log: log)
        client.connect()
        await client.waitForSync()
        let first = await api.recommendationCursors
        XCTAssertEqual(first, [101], "Initial ranking includes both offline batches")

        try await log.logTelevisionEvent(.playPause)
        try await log.logTelevisionEvent(.playbackTime(seconds: 20, mediaKind: .video, mediaTitle: "Home movie"))
        client.eventsChanged()
        await client.waitForSync()
        let afterFiles = await api.recommendationCursors
        XCTAssertEqual(afterFiles, first)

        try await log.logTelevisionEvent(start)
        client.eventsChanged()
        await client.waitForSync()
        try await log.logTelevisionEvent(.playbackTime(seconds: 90, mediaKind: .audio, seriesName: "A", season: 1, episode: 1))
        client.eventsChanged()
        await client.waitForSync()
        try await log.logTelevisionEvent(.episodeFinished(seriesName: "A", season: 1, episode: 1))
        client.eventsChanged()
        await client.waitForSync()
        let afterEpisodes = await api.recommendationCursors
        XCTAssertEqual(afterEpisodes, [101, 104, 105, 106])
    }

    @MainActor
    func testDisconnectDiscardsRecommendationResponse() async {
        let client = model()
        await api.holdNextRecommendation()
        client.connect()
        let stop = Task {
            for await _ in api.started.stream { break }
            client.disconnect()
            api.resume.continuation.finish()
        }
        await client.waitForSync()
        await stop.value
        XCTAssertFalse(client.isEnabled)
        XCTAssertTrue(client.recommendations.isEmpty)
        XCTAssertNil(client.problem)
    }

    @MainActor
    func testRecommendationFailureDoesNotBlockEvents() async throws {
        let log = try LocalAnalytics(path: ":memory:")
        try await log.logEvent("app_launch")
        let client = model(log: log)
        await api.failNextRecommendation()
        client.connect()
        await client.waitForSync()
        XCTAssertTrue(client.isConnected)
        XCTAssertNotNil(client.problem)
        let sent = await api.batches
        XCTAssertEqual(sent, [[1]])
        client.becameActive()
        await client.waitForSync()
        XCTAssertNil(client.problem)
        XCTAssertEqual(client.recommendations.first?.seriesName, "C")
        let retried = await api.batches
        XCTAssertEqual(sent, retried)
    }

    func testLoopbackServerIsAvailableOnlyOnTheHostMac() {
        let local = "http://localhost:9100"
        #if targetEnvironment(simulator) || targetEnvironment(macCatalyst)
        XCTAssertEqual(CloudHTTP.configuredServer(address: ""), URL(string: "http://127.0.0.1:9000"))
        XCTAssertEqual(CloudHTTP.configuredServer(address: local), URL(string: local))
        #else
        XCTAssertNil(CloudHTTP.configuredServer(address: ""))
        XCTAssertNil(CloudHTTP.configuredServer(address: local))
        #endif
        XCTAssertNil(CloudHTTP.configuredServer(address: "http://localhost.example.test:9000"))
        XCTAssertNil(CloudHTTP.configuredServer(address: "http://user@127.0.0.1:9000"))
    }

    func testConfigurationRejectsInsecureOrCredentialedServers() {
        XCTAssertEqual(CloudHTTP.configuredServer(address: server.absoluteString), server)
        for address in ["http://sync.example.test", "https://a:b@sync.example.test", "https://sync.example.test?key=a",
                        "https://sync.example.test#fragment", "https:///missing-host", "/localhost"] {
            XCTAssertNil(CloudHTTP.configuredServer(address: address))
        }
    }

    @MainActor
    func testConfirmedMergeUsesReviewedProfile() async throws {
        let client = model()
        client.setFollowing(true, for: "A")
        await api.propose(revision: 2)
        client.connect()
        await client.waitForSync()
        let review = try XCTUnwrap(client.conflict)
        client.resolveConflict(.replaceLocal, reviewID: review.id)
        await client.waitForSync()
        XCTAssertEqual(client.user.follows, review.proposed.follows)
        XCTAssertEqual(client.user.username, "alice")
        XCTAssertEqual(client.user.revision, 3)
    }
}

private actor CloudProbe: CloudAPI {
    private(set) var issued = 0
    private(set) var revocations = 0
    private(set) var batches: [[Int64]] = []
    private(set) var recommendationCursors: [Int64] = []
    private(set) var submitted: [(CloudProfile, CloudResolution?)] = []
    private var revision: Int?
    private var proposedFollows: [String] = []
    private var hold = false
    private var holdRecommendation = false
    private var failRecommendation = false
    let started = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()

    func holdNextBatch() { hold = true }
    func propose(revision: Int, follows: [String] = ["A", "B"]) {
        self.revision = revision
        proposedFollows = follows
    }

    func issue(installationID: UUID, localUserID: UUID, restoring: CloudToken?) -> CloudToken {
        issued += 1
        return CloudToken(accessToken: "test", userID: UUID(), installationID: installationID)
    }

    func sync(_ user: CloudProfile, resolution: CloudResolution?, token: CloudToken) -> CloudProfileResult {
        submitted.append((user, resolution))
        var result = user
        if let revision {
            let conflict = resolution == nil || user.revision != revision
            if resolution == .duplicate && !conflict {
                result.localUserID = UUID()
            } else {
                result.username = "alice"
                result.follows = proposedFollows
            }
            result.revision = conflict ? revision : revision + 1
            return CloudProfileResult(profile: result, conflict: conflict)
        }
        result.revision = 1
        return CloudProfileResult(profile: result, conflict: false)
    }

    func upload(events: [CloudEvent], token: CloudToken) async {
        batches.append(events.map(\.id))
        if hold {
            hold = false
            started.continuation.yield()
            // Deliver even after cancellation, just like a late HTTP response.
            for await _ in resume.stream {}
        }
    }

    func failNextRecommendation() { failRecommendation = true }
    func holdNextRecommendation() { holdRecommendation = true }
    func recommendations(token: CloudToken) async throws -> [CloudRecommendation] {
        recommendationCursors.append(batches.last?.last ?? 0)
        if holdRecommendation {
            holdRecommendation = false
            started.continuation.yield()
            for await _ in resume.stream {}
        }
        if failRecommendation {
            failRecommendation = false
            throw CloudError.unavailable
        }
        return [.init(seriesName: "C", score: 1)]
    }
    func upload(media: CloudMediaRecord, token: CloudToken) {}
    func transcript(for hash: String, token: CloudToken) -> CloudMediaTranscript? { nil }
    func revoke(token: CloudToken) { revocations += 1 }
    nonisolated func cancel() {}
}
