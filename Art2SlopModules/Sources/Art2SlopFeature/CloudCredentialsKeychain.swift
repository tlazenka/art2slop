#if canImport(Security)
import Foundation
import Security

struct CloudKeychain: CloudCredentialVault {
    private let servicePrefix = "com.muttniks.art2slop.cloud.v1."

    /// Scope every operation to this service and server. The account is
    /// specific to one installation, including when iCloud sync is enabled.
    private func query(_ server: URL, _ id: UUID? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix + server.absoluteString,
            kSecAttrSynchronizable as String: true,
        ]
        if let id { query[kSecAttrAccount as String] = id.uuidString }
        return query
    }

    private func attributes(matching query: [String: Any]) throws -> [[String: Any]] {
        // Password data can only be requested one item at a time.
        var search = query
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        search[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw CloudCredentialError.keychain(status) }
        guard let items = result as? [[String: Any]] else { throw CloudCredentialError.invalidCredential }
        return items
    }

    func installations(server: URL) throws -> [UUID] {
        try attributes(matching: query(server)).compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String else { return nil }
            return UUID(uuidString: account)
        }
    }

    func read(server: URL, installationID: UUID) throws -> CloudCredentialRecord? {
        var search = query(server, installationID)
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CloudCredentialError.keychain(status) }
        guard let data = result as? Data else { throw CloudCredentialError.invalidCredential }
        return try JSONDecoder().decode(CloudCredentialRecord.self, from: data)
    }

    func insert(_ record: CloudCredentialRecord, server: URL) throws {
        var item = query(server, record.token.installationID)
        // Migrates with encrypted backups and supports iCloud Keychain sync.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData as String] = try JSONEncoder().encode(record)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw CloudCredentialError.keychain(status) }
    }

    func deleteInstallation(_ id: UUID) throws {
        // Only enumerate attributes for this device. Each delete also names
        // one exact art2slop service, preserving other apps and devices.
        let account: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: true,
        ]
        for item in try attributes(matching: account) {
            guard let service = item[kSecAttrService as String] as? String, service.hasPrefix(servicePrefix) else { continue }
            var removal = account
            removal[kSecAttrService as String] = service
            let deleted = SecItemDelete(removal as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
                throw CloudCredentialError.keychain(deleted)
            }
        }
    }
}
#endif
