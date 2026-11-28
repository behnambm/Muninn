import Foundation
import Security

/// Store failed-prune intent separately from the Keychain so a locked Keychain cannot undo it.
final class DefaultsPruneGuard: PruneGuard {
    private let key = "local.muninn.bluetooth.prunePending"
    private let defaults = UserDefaults.standard
    var pending: Bool { defaults.bool(forKey: key) }
    func setPending(_ value: Bool) throws {
        if value { defaults.set(true, forKey: key) } else { defaults.removeObject(forKey: key) }
        guard defaults.synchronize(), pending == value else { throw CocoaError(.fileWriteUnknown) }
    }
}

final class KeychainStore: PairStore {
    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.muninn.bluetooth", kSecAttrAccount as String: "paired-phone-v1"]
    }
    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    func load() throws -> PairRecord? {
        var query = item; query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }; try check(status)
        guard let bytes = result as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode(PairRecord.self, from: bytes)
    }
    func save(_ record: PairRecord) throws {
        var entry = item; entry[kSecValueData as String] = try JSONEncoder().encode(record)
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        // Add, never overwrite another accepted credential.
        try check(SecItemAdd(entry as CFDictionary, nil))
    }
    func revoke() throws {
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
