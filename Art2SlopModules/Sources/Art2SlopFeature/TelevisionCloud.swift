import Foundation
import LocalAnalytics
import Observation
import Art2SlopModel

private extension CloudEvent {
    var affectsRecommendations: Bool {
        switch TrackingEvent.Name(rawValue: event) {
        case .playEpisode, .episodeFinished:
            return true
        case .playbackTime:
            // Both episodes and standalone files can have audio or video tracks.
            guard let fields = try? JSONSerialization.jsonObject(with: Data(properties.utf8)) as? [String: Any]
            else { return false }
            return fields[TrackingEvent.Key.seriesName.rawValue] is String
        default:
            return false
        }
    }
}

/// Each server reply gets its own identity, even if a retry returns the same values.
struct CloudProfileReview: Identifiable, Sendable {
    enum Decision { case replaceLocal, keepBoth, workOffline }

    let id = UUID()
    let local: CloudProfile
    let proposed: CloudProfile
}

/// The profile and upload checkpoint survive offline launches. Only the
/// Keychain holds credentials. Consent is for one specific server.
private struct CloudPreferences: Codable {
    var user = CloudProfile()
    var server: URL?
    var enabled = false
    var account: UUID?
    var installation: UUID?
    var lastEvent: Int64 = 0
}

@MainActor
@Observable
final class TelevisionCloud: CloudMediaSyncing {
    private static let key = "TelevisionCloud.v1"
    private let defaults: UserDefaults
    private let server: URL?
    private let credentials: CloudCredentials
    private let log: LocalAnalytics?
    private let makeAPI: (URL) -> any CloudAPI
    private let uploadLibrary: @MainActor () async throws -> Void
    private var saved: CloudPreferences
    private var api: (any CloudAPI)?
    private var token: CloudToken?
    private var generation = 0
    private var syncTask: Task<Void, Never>?
    private var libraryTask: Task<Void, Never>?
    private var signOutTask: Task<Void, Error>?
    private var revocationTask: Task<Void, Never>?
    private var needsProfile = false
    private var needsLibrary = false
    private var needsEvents = false
    private var uploads = 0

    private(set) var conflict: CloudProfileReview?
    private(set) var recommendations: [CloudRecommendation] = []
    private(set) var hasCredential = false
    private(set) var isConnected = false
    var problem: String?

    var user: CloudProfile { saved.user }
    var isEnabled: Bool { saved.enabled }
    var isSigningOut: Bool { signOutTask != nil }
    var isUploading: Bool { uploads > 0 || libraryTask != nil || (syncTask != nil && token != nil) }
    var hasServer: Bool { server != nil }
    var serverName: String { server?.absoluteString ?? "Server not configured" }
    var status: String {
        if isSigningOut { return "Signing out…" }
        if !isEnabled { return "Offline" }
        if conflict != nil { return "Review profile changes" }
        if problem != nil { return "Sync needs attention" }
        if !isConnected { return "Connecting…" }
        return isUploading ? "Syncing…" : "Connected"
    }

    init(defaults: UserDefaults, server: URL?, credentials: CloudCredentials, log: LocalAnalytics?,
         makeAPI: @escaping (URL) -> any CloudAPI = CloudHTTP.init(server:),
         uploadLibrary: @escaping @MainActor () async throws -> Void) {
        self.defaults = defaults
        self.server = server
        self.credentials = credentials
        self.log = log
        self.makeAPI = makeAPI
        self.uploadLibrary = uploadLibrary
        var profile = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(CloudPreferences.self, from: $0)
        } ?? CloudPreferences()
        if profile.server != server {
            profile.server = server
            profile.enabled = false
            profile.account = nil
            profile.user.revision = nil
            profile.lastEvent = 0
        }
        saved = profile
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key)
    }

    /// Called by the scene after attaching the media service. An offline
    /// launch may check for a local sign-out option, but opens no HTTP session.
    func start() {
        guard !isSigningOut, let server else { return }
        if isEnabled {
            retry()
        } else {
            let session = generation
            Task {
                let cached = try? await credentials.cachedToken(server: server)
                if session == generation { hasCredential = cached != nil }
            }
        }
    }

    func connect() {
        guard server != nil else { problem = CloudError.missingServer.localizedDescription; return }
        guard !isEnabled, !isSigningOut else { return }
        saved.enabled = true
        persist()
        retry()
    }

    func retry() {
        guard isEnabled, conflict == nil, !isSigningOut, let server else { return }
        problem = nil
        if api == nil { api = makeAPI(server) }
        needsLibrary = true
        needsProfile = true
        schedule()
    }

    func becameActive() {
        guard isEnabled, conflict == nil, syncTask == nil else { return }
        if !isConnected || problem != nil {
            retry()
        } else {
            // Check for edits on other devices without re-uploading the library.
            needsProfile = true
            schedule()
        }
    }

    func disconnect() {
        generation &+= 1
        saved.enabled = false
        persist()
        syncTask?.cancel()
        libraryTask?.cancel()
        api?.cancel()
        syncTask = nil
        libraryTask = nil
        api = nil
        token = nil
        uploads = 0
        needsProfile = false
        needsEvents = false
        needsLibrary = false
        isConnected = false
        recommendations = []
        conflict = nil
        problem = nil
    }

    /// Called after confirmation. Stop uploads before yielding and leave the
    /// next offline profile independent of both the old account and its cursor.
    func signOut() async throws {
        if let signOutTask { return try await signOutTask.value }
        let endpoint = isEnabled ? server : nil
        let syncing = syncTask
        let uploading = libraryTask
        disconnect()
        let task = Task {
            defer { signOutTask = nil }
            let old = try await credentials.signOut(server: endpoint)
            await syncing?.value
            await uploading?.value
            hasCredential = false
            saved = CloudPreferences(server: server)
            persist()

            // A slow or unreachable server must not hold up the local wipe.
            // The old token authorizes only this request, never a new session.
            guard let endpoint, let old else { return }
            let client = makeAPI(endpoint)
            revocationTask = Task {
                defer { client.cancel() }
                try? await client.revoke(token: old)
            }
        }
        signOutTask = task
        try await task.value
    }

    func saveUsername(_ username: String) {
        guard !isSigningOut, let validated = AccountUsername(username), validated.value != user.username else { return }
        saved.user.username = validated.value
        profileChanged()
    }

    /// Only a real change should invalidate a merge proposal or record an event.
    @discardableResult
    func setFollowing(_ following: Bool, for title: String) -> Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSigningOut, !name.isEmpty, name.unicodeScalars.count <= 512,
              user.follows.contains(name) != following else { return false }
        if following {
            saved.user.follows.append(name)
            saved.user.follows.sort()
        } else {
            saved.user.follows.removeAll { $0 == name }
        }
        profileChanged()
        return true
    }

    private func profileChanged() {
        persist()
        guard isEnabled else { return }
        // A local edit also invalidates any outstanding merge proposal.
        conflict = nil
        needsProfile = true
        schedule()
    }

    func resolveConflict(_ decision: CloudProfileReview.Decision, reviewID: UUID) {
        guard let review = conflict, review.id == reviewID, review.local == user, isEnabled else { return }
        let resolution: CloudResolution
        switch decision {
        case .workOffline:
            disconnect()
            return
        case .replaceLocal: resolution = .merge
        case .keepBoth: resolution = .duplicate
        }
        conflict = nil
        problem = nil
        needsProfile = true
        needsLibrary = true
        schedule(decision: (resolution, review.proposed))
    }

    func eventsChanged() {
        guard isEnabled else { return }
        schedule()
    }

    /// Coalesce a burst of events into one drain. Only one profile write
    /// can be in flight, and an old session cannot acknowledge new work.
    private func schedule(decision: (CloudResolution, CloudProfile)? = nil) {
        guard let api, let server, isEnabled, conflict == nil else { return }
        needsEvents = true
        guard syncTask == nil else { return }
        let session = generation
        let reviewedUser = user
        syncTask = Task {
            defer { if session == generation { syncTask = nil } }
            do {
                let localID = user.localUserID
                let credential = try await credentials.token(server: server, localUserID: localID) { device, old in
                    try await api.issue(installationID: device, localUserID: localID, restoring: old)
                }
                try check(session)
                hasCredential = true
                token = credential
                if saved.account != credential.userID || saved.installation != credential.installationID {
                    saved.account = credential.userID
                    saved.installation = credential.installationID
                    saved.lastEvent = 0
                    saved.user.revision = nil
                    persist()
                    needsProfile = true
                }
                // A decision only authorizes the exact local values shown to
                // the user, even if an edit raced the Keychain lookup.
                var choice = user == reviewedUser ? decision : nil
                var needsRecommendations = false
                while needsProfile || needsEvents || needsRecommendations {
                    try check(session)
                    if needsProfile {
                        needsProfile = false
                        let local = user
                        var request = local
                        if let choice { request.revision = choice.1.revision }
                        let reply: CloudProfileResult
                        do { reply = try await api.sync(request, resolution: choice?.0, token: credential) }
                        catch {
                            if session == generation, user == local, let choice {
                                conflict = CloudProfileReview(local: local, proposed: choice.1)
                            }
                            throw error
                        }
                        try check(session)
                        choice = nil
                        guard let revision = reply.profile.revision else { throw CloudError.invalidResponse }
                        // Never overwrite an edit made while awaiting Postgres.
                        if user != local {
                            if !reply.conflict, reply.profile.localUserID == local.localUserID {
                                saved.user.revision = revision
                                persist()
                            }
                            needsProfile = true
                            continue
                        }
                        if reply.conflict {
                            conflict = CloudProfileReview(local: local, proposed: reply.profile)
                            isConnected = false
                            recommendations = []
                            return
                        }
                        saved.user = reply.profile
                        persist()
                        isConnected = true
                        if let log { try await log.setUserID(user.localUserID.uuidString) }
                        try check(session)
                        if needsLibrary { startLibraryUpload(session: session) }
                        needsRecommendations = true
                    } else if needsEvents {
                        needsEvents = false
                        if let log, try await uploadEvents(log, api, credential, session: session) {
                            needsRecommendations = true
                        }
                    } else {
                        // Rank once after the profile and every pending batch have
                        // reached Postgres, including offline playback history.
                        needsRecommendations = false
                        do {
                            let suggestions = try await api.recommendations(token: credential)
                            try check(session)
                            if !needsProfile { recommendations = suggestions }
                        } catch {
                            try check(session)
                            // Recommendations can fail independently of uploads.
                            recommendations = []
                            problem = message(for: error)
                        }
                    }
                }
            } catch {
                guard generation == session else { return }
                needsProfile = true
                if case CloudError.rejected = error {
                    // Also allow opting out of a revoked restore credential.
                    hasCredential = true
                    isConnected = false
                }
                problem = message(for: error)
            }
        }
    }

    /// Returns whether this drain updated the server's recommendation inputs.
    private func uploadEvents(_ log: LocalAnalytics, _ api: any CloudAPI,
                              _ credential: CloudToken, session: Int) async throws -> Bool {
        var playbackChanged = false
        while true {
            let batch = try await CloudEvent.batch(from: log, after: saved.lastEvent)
            try check(session)
            guard let last = batch.last else { return playbackChanged }
            try await api.upload(events: batch, token: credential)
            try check(session)
            saved.lastEvent = last.id
            persist()
            playbackChanged = playbackChanged || batch.contains(where: \.affectsRecommendations)
            if batch.count < 100 { return playbackChanged }
        }
    }

    private func startLibraryUpload(session: Int) {
        guard libraryTask == nil else { return }
        needsLibrary = false
        libraryTask = Task {
            defer { if generation == session { libraryTask = nil } }
            do { try await uploadLibrary() }
            catch { if generation == session { problem = message(for: error) } }
        }
    }

    var isCloudEnabled: Bool {
        get async {
            if isEnabled, !isConnected { await syncTask?.value }
            return isEnabled && isConnected && conflict == nil
        }
    }

    func lookupTranscript(contentHash: String) async -> CloudMediaTranscript? {
        guard isConnected, let api, let token else { return nil }
        let session = generation
        do {
            let result = try await api.transcript(for: contentHash, token: token)
            try check(session)
            return result
        } catch {
            // A failed lookup is a cache miss. Local speech can still run.
            return nil
        }
    }

    func uploadMedia(_ record: CloudMediaRecord) async throws {
        guard isConnected, let api, let token else { throw CancellationError() }
        let session = generation
        uploads += 1
        defer { if session == generation { uploads -= 1 } }
        do {
            try await api.upload(media: record, token: token)
            try check(session)
        } catch {
            if session == generation, !Task.isCancelled { problem = message(for: error) }
            throw error
        }
    }

    private func check(_ session: Int) throws {
        try Task.checkCancellation()
        guard isEnabled, generation == session else { throw CancellationError() }
    }

    private func message(for error: Error) -> String {
        if error is CloudCredentialError { return "Couldn’t access the device credential. Please try again." }
        return (error as? LocalizedError)?.errorDescription ?? CloudError.unavailable.localizedDescription
    }

    /// Barrier for package tests and explicit refreshes.
    func waitForSync() async {
        await syncTask?.value
        await libraryTask?.value
        _ = await signOutTask?.result
        await revocationTask?.value
    }
}
