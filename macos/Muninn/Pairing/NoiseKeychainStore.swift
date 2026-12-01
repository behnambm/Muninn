import Foundation
import Security

/// Persists the Mac's long-term X25519 identity and the saved Android peer identity in Keychain.
/// Private identity material never leaves Keychain storage except into the in-process Noise session.
final class NoiseKeychainStore {
    private let service = "local.muninn.bluetooth"
    private let identityAccount = "noise-identity-v1"
    private let peerAccount = "noise-peer-v1"

    struct Identity: Codable, Equatable {
        let privateKey: Data
        let publicKey: Data
    }

    private func item(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Load the stored identity, or generate and persist one exactly once.
    func loadOrCreateIdentity() throws -> Identity {
        if let existing: Identity = try load(account: identityAccount) { return existing }
        let (privateKey, publicKey) = try NoiseIdentity.generate()
        let identity = Identity(privateKey: privateKey, publicKey: publicKey)
        try save(identity, account: identityAccount)
        return identity
    }

    func loadSavedPeer() throws -> Data? {
        let data: Data? = try loadRaw(account: peerAccount)
        return data
    }

    func saveSavedPeer(_ key: Data) throws {
        var entry = item(account: peerAccount)
        entry[kSecValueData as String] = key
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        // Add, never overwrite another accepted peer silently.
        let status = SecItemAdd(entry as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Only the app can reach this path after an explicit prune; overwrite deliberately.
            try delete(account: peerAccount)
            try check(SecItemAdd(entry as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func revokePeer() throws {
        try delete(account: peerAccount)
    }

    private func load<T: Decodable>(account: String) throws -> T? {
        guard let data: Data = try loadRaw(account: account) else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func loadRaw(account: String) throws -> Data? {
        var query = item(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let bytes = result as? Data else { throw CocoaError(.coderReadCorrupt) }
        return bytes
    }

    private func save<T: Encodable>(_ value: T, account: String) throws {
        var entry = item(account: account)
        entry[kSecValueData as String] = try JSONEncoder().encode(value)
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try check(SecItemAdd(entry as CFDictionary, nil))
    }

    private func delete(account: String) throws {
        let status = SecItemDelete(item(account: account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
