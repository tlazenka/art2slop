import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LocalAnalytics

/// The local identity exists before sign-in. The server account and the
/// installation that owns a bearer are separate identities.
struct CloudProfile: Codable, Equatable, Sendable {
    var localUserID = UUID()
    var username: String?
    var follows: [String] = []
    var revision: Int?
}

struct CloudProfileResult: Codable, Sendable {
    let profile: CloudProfile
    let conflict: Bool
}

enum CloudResolution: String, Codable, Sendable {
    case merge, duplicate
}

struct CloudRecommendation: Codable, Identifiable, Equatable, Sendable {
    let seriesName: String
    let score: Double
    var id: String { seriesName }
}

struct CloudEvent: Codable, Equatable, Sendable {
    let id: Int64
    let occurredAt: Double
    let event: String
    let properties: String
    let sessionID: String?
    let localUserID: String?

    /// IDs are the SQLite insertion order, even when the clock changes.
    static func batch(from log: LocalAnalytics, after cursor: Int64) async throws -> [Self] {
        try await log.read("""
            SELECT id, occurred_at, event, properties, session_id, user_id FROM analytics
            WHERE id > :after ORDER BY id LIMIT 100
            """, parameters: ["after": .integer(cursor)]).map { row in
                guard case let .integer(id) = row["id"], let date = row["occurred_at"].double,
                      let event = row["event"].string, let properties = row["properties"].string else {
                    throw LocalAnalyticsError.invalidValue("analytics")
                }
                return Self(id: id, occurredAt: date, event: event, properties: properties,
                            sessionID: row["session_id"].string, localUserID: row["user_id"].string)
            }
    }
}

protocol CloudAPI: Sendable {
    func issue(installationID: UUID, localUserID: UUID, restoring: CloudToken?) async throws -> CloudToken
    func sync(_ user: CloudProfile, resolution: CloudResolution?, token: CloudToken) async throws -> CloudProfileResult
    func upload(events: [CloudEvent], token: CloudToken) async throws
    func upload(media: CloudMediaRecord, token: CloudToken) async throws
    func transcript(for hash: String, token: CloudToken) async throws -> CloudMediaTranscript?
    func recommendations(token: CloudToken) async throws -> [CloudRecommendation]
    func revoke(token: CloudToken) async throws
    func cancel()
}

enum CloudError: LocalizedError {
    case missingServer, rejected, unavailable, invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingServer: return "Configure a secure art2slop server address for this build."
        case .rejected: return "This device’s credential was rejected. Sign out before connecting again."
        case .unavailable: return "The server is unavailable. Your changes are saved locally."
        case .invalidResponse: return "The server returned an unexpected response. Your local data is safe."
        }
    }
}

/// Avoid forwarding a bearer or a POST body to a different destination.
private final class CloudRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class CloudHTTP: CloudAPI {
    private let server: URL
    private let session: URLSession

    static func configuredServer(address: String) -> URL? {
        #if targetEnvironment(simulator) || targetEnvironment(macCatalyst)
        if address.isEmpty { return URL(string: "http://127.0.0.1:9000") }
        #endif
        guard let url = URL(string: address), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        #if targetEnvironment(simulator) || targetEnvironment(macCatalyst)
        if url.scheme == "http", ["localhost", "127.0.0.1"].contains(host) { return url }
        #endif
        return url.scheme == "https" ? url : nil
    }

    init(server: URL) {
        self.server = server
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: CloudRedirectPolicy(), delegateQueue: nil)
    }

    func cancel() { session.invalidateAndCancel() }

    private struct Empty: Codable {}
    private struct ProfileRequest: Encodable {
        let localUserID: UUID
        let username: String?
        let follows: [String]
        let expectedRevision: Int?
        let resolution: CloudResolution?
    }
    private struct TranscriptResult: Decodable { let transcript: CloudMediaTranscript? }
    private struct Recommendations: Decodable { let recommendations: [CloudRecommendation] }

    func issue(installationID: UUID, localUserID: UUID, restoring: CloudToken?) async throws -> CloudToken {
        try await post("auth/token", ["localUserID": localUserID], token: restoring, installationID: installationID)
    }

    func sync(_ user: CloudProfile, resolution: CloudResolution?, token: CloudToken) async throws -> CloudProfileResult {
        let request = ProfileRequest(localUserID: user.localUserID, username: user.username, follows: user.follows,
                                     expectedRevision: user.revision, resolution: resolution)
        return try await post("profile", request, token: token)
    }

    func upload(events: [CloudEvent], token: CloudToken) async throws {
        let _: Empty = try await post("events", ["events": events], token: token)
    }

    func upload(media: CloudMediaRecord, token: CloudToken) async throws {
        let _: Empty = try await post("media", media, token: token)
    }

    func transcript(for hash: String, token: CloudToken) async throws -> CloudMediaTranscript? {
        let result: TranscriptResult = try await post("transcript", ["contentHash": hash], token: token)
        return result.transcript
    }

    func recommendations(token: CloudToken) async throws -> [CloudRecommendation] {
        let result: Recommendations = try await post("recommendations", Empty(), token: token)
        return result.recommendations
    }

    func revoke(token: CloudToken) async throws {
        let _: Empty = try await post("signout", Empty(), token: token)
    }

    private func post<Body: Encodable, Response: Decodable>(
        _ path: String, _ body: Body, token: CloudToken?, installationID: UUID? = nil
    ) async throws -> Response {
        try Task.checkCancellation()
        guard let device = installationID ?? token?.installationID else { throw CloudError.rejected }
        var request = URLRequest(url: server.appendingPathComponent("v1").appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(device.uuidString, forHTTPHeaderField: "X-Installation-ID")
        if let token { request.setValue("Bearer " + token.accessToken, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalidResponse }
        switch http.statusCode {
        case 200: return try JSONDecoder().decode(Response.self, from: data)
        case 401, 403: throw CloudError.rejected
        case 500...599: throw CloudError.unavailable
        default: throw CloudError.invalidResponse
        }
    }
}
