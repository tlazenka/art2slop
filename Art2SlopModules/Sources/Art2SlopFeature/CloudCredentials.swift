import Foundation

/// The server issues a non-expiring bearer today. The same envelope can
/// carry a refresh credential and an access deadline when rotation is added.
struct CloudToken: Codable, Sendable, Equatable, CustomStringConvertible {
    let accessToken: String
    let userID: UUID
    let installationID: UUID
    let refreshToken: String?
    let expiresAt: Date?

    init(accessToken: String, userID: UUID, installationID: UUID, refreshToken: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.userID = userID
        self.installationID = installationID
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    var description: String { "CloudToken(<redacted>)" }
}

enum CloudCredentialError: Error {
    case invalidCredential
    case anotherConnectionInProgress
    case keychain(Int32)
}

/// Only the vault stores secrets. Each installation has its own Keychain
/// item, so a restored device can enroll without replacing the original.
struct CloudCredentialRecord: Codable, Sendable {
    let token: CloudToken
    let localUserID: UUID
    let created: Date
}

protocol CloudCredentialVault: Sendable {
    func installations(server: URL) throws -> [UUID]
    func read(server: URL, installationID: UUID) throws -> CloudCredentialRecord?
    func insert(_ record: CloudCredentialRecord, server: URL) throws
    func deleteInstallation(_ id: UUID) throws
}

/// One actor shared across app scenes. The task owns both issuance and
/// persistence. A cancelled caller cannot cancel another caller's sign-in.
actor CloudCredentials {
    #if canImport(Security)
    static let shared = CloudCredentials(
        directory: URL.applicationSupportDirectory.appendingPathComponent("Art2SlopInstallation", isDirectory: true),
        vault: CloudKeychain()
    )
    #endif

    private struct Installation: Codable {
        var id = UUID()
        // Older versions only retired credentials on the configured server.
        var signedOutServers: Set<URL> = []
        // After a local wipe, another installation's iCloud credential must
        // never silently restore the previous account, even on a server change.
        var suppressRestore: Bool?
    }

    private struct Flight {
        let server: URL
        let localUserID: UUID
        let task: Task<CloudToken, Error>
    }

    private let directory: URL
    private let vault: any CloudCredentialVault
    // A transport that tries to authorize its own enrollment request must
    // fail promptly instead of waiting on the very request it is serving.
    @TaskLocal private static var issuing = false
    private var flight: Flight?
    private var signingOut = false
    private var generation = 0

    init(directory: URL, vault: any CloudCredentialVault) {
        self.directory = directory
        self.vault = vault
    }

    func token(
        server: URL, localUserID: UUID,
        fetch: @escaping @Sendable (UUID, CloudToken?) async throws -> CloudToken
    ) async throws -> CloudToken {
        guard !Self.issuing else { throw CloudCredentialError.anotherConnectionInProgress }
        try Task.checkCancellation()
        guard !signingOut else { throw CancellationError() }
        let attempt = generation
        let request: Task<CloudToken, Error>
        if let flight {
            guard flight.server == server, flight.localUserID == localUserID else {
                throw CloudCredentialError.anotherConnectionInProgress
            }
            request = flight.task
        } else {
            let device = try installation()
            if let saved = try currentToken(server: server, device: device) { return saved }
            let previous = device.suppressRestore == true || device.signedOutServers.contains(server) ? nil :
                try restorableToken(server: server, localUserID: localUserID)
            request = Task {
                defer { flight = nil }
                try Task.checkCancellation()
                let token = try await Self.$issuing.withValue(true) {
                    try await fetch(device.id, previous)
                }
                try Task.checkCancellation()
                guard token.installationID == device.id, !token.accessToken.isEmpty,
                      previous == nil || previous?.userID == token.userID else {
                    throw CloudCredentialError.invalidCredential
                }
                let record = CloudCredentialRecord(token: token, localUserID: localUserID, created: Date())
                try vault.insert(record, server: server)
                return token
            }
            flight = Flight(server: server, localUserID: localUserID, task: request)
        }
        let value = try await request.value
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        return value
    }

    /// Never send a different installation's token on normal app requests.
    func cachedToken(server: URL) throws -> CloudToken? {
        guard !signingOut else { throw CancellationError() }
        return try currentToken(server: server, device: installation())
    }

    /// Clear this installation on every endpoint, including when the app no
    /// longer has a configured server. Return only the token we may revoke.
    func signOut(server: URL?) async throws -> CloudToken? {
        guard !Self.issuing else { throw CloudCredentialError.anotherConnectionInProgress }
        guard !signingOut else { throw CancellationError() }
        signingOut = true
        defer { signingOut = false }
        generation &+= 1
        if let flight {
            flight.task.cancel()
            _ = await flight.task.result
        }
        let device = try installation()
        // Even a damaged token must be deletable. Never rotate the identity
        // before successful removal or a retry would lose the old UUID.
        let token = server.flatMap { try? currentToken(server: $0, device: device) }
        try vault.deleteInstallation(device.id)
        try save(Installation(suppressRestore: true))
        return token
    }

    private func currentToken(server: URL, device: Installation) throws -> CloudToken? {
        guard let record = try vault.read(server: server, installationID: device.id) else { return nil }
        guard record.token.installationID == device.id, !record.token.accessToken.isEmpty else {
            throw CloudCredentialError.invalidCredential
        }
        return record.token
    }

    private func restorableToken(server: URL, localUserID: UUID) throws -> CloudToken? {
        let records = try vault.installations(server: server).compactMap {
            try vault.read(server: server, installationID: $0)
        }
        let matching = records.filter { $0.localUserID == localUserID }
        let choices = matching.isEmpty ? records : matching
        // Don't guess between multiple different accounts on a shared device.
        guard Set(choices.map { $0.token.userID }).count == 1 else { return nil }
        return choices.max { $0.created < $1.created }?.token
    }

    private var identityFile: URL { directory.appendingPathComponent("installation.json") }

    private func installation() throws -> Installation {
        do {
            return try JSONDecoder().decode(Installation.self, from: Data(contentsOf: identityFile))
        } catch CocoaError.fileReadNoSuchFile {
            // Only a missing file warrants a new installation identity.
        }
        let fresh = Installation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Preserve the offline user on restore, but give the new device a
        // separate installation, analytics cursor and credential.
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try save(fresh)
        return fresh
    }

    private func save(_ device: Installation) throws {
        try JSONEncoder().encode(device).write(to: identityFile, options: .atomic)
    }
}
