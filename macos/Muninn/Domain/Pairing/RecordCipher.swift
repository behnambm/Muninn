import Foundation
import CryptoKit

/// The text nonce and role are authenticated verbatim; the saved key is decoded, not UTF-8 hex.
enum ResumeProof {
    enum Role: String { case server, client }

    static func bytes(_ hex: Substring, count: Int) -> Data? {
        let ascii = Array(hex.utf8)
        guard ascii.count == count * 2 else { return nil }
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 97...102: byte - 87
            default: nil
            }
        }
        var result = Data()
        result.reserveCapacity(count)
        for index in stride(from: 0, to: ascii.count, by: 2) {
            guard let high = nibble(ascii[index]), let low = nibble(ascii[index + 1]) else { return nil }
            result.append(high * 16 + low)
        }
        return result
    }

    static func hex<D: Sequence>(_ data: D) -> String where D.Element == UInt8 {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func nonce() -> String {
        SymmetricKey(size: .bits128).withUnsafeBytes { hex($0) }
    }

    static func input(_ role: Role, _ android: String, _ mac: String) -> Data {
        Data("muninn-resume-v1|\(role.rawValue)|\(android)|\(mac)".utf8)
    }

    static func tag(_ role: Role, _ android: String, _ mac: String, key: Data) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: input(role, android, mac), using: SymmetricKey(data: key)))
    }

    /// A fresh unlinkable discovery hint avoids bonding unrelated Macs. Never grants authorization.
    static func hint(key: Data, nonce: Data) -> Data {
        precondition(nonce.count == 8)
        let tag = HMAC<SHA256>.authenticationCode(
            for: Data(("muninn-hint-v1|" + hex(nonce)).utf8),
            using: SymmetricKey(data: key)
        )
        return Data([1]) + nonce + Data(tag.prefix(8))
    }

    static func verifyClient(_ tag: Substring, android: String, mac: String, key: Data) -> Bool {
        guard let raw = bytes(tag, count: 32) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(
            raw,
            authenticating: input(.client, android, mac),
            using: SymmetricKey(data: key)
        )
    }
}

/// AES-256-GCM for authenticated legacy BLE sessions. Noise-paired sessions use Noise transport.
enum RecordCipher {
    static let prefix = "E "
    static let aadAndroidToMac = Data("muninn-record-v1|android->mac".utf8)
    static let aadMacToAndroid = Data("muninn-record-v1|mac->android".utf8)
    private static let info = Data("muninn-session-v1".utf8)

    /// Resume supplies both nonces; first pairing supplies neither (salt is 32 zero bytes).
    static func deriveSessionKey(tokenHex: String, androidNonceHex: String?, macNonceHex: String?) -> SymmetricKey {
        guard let inputKey = ResumeProof.bytes(Substring(tokenHex), count: 16) else {
            return SymmetricKey(size: .bits256)
        }
        var salt = Data(count: 32)
        if let androidNonceHex, let macNonceHex,
           let androidNonce = ResumeProof.bytes(Substring(androidNonceHex), count: 16),
           let macNonce = ResumeProof.bytes(Substring(macNonceHex), count: 16) {
            salt = macNonce + androidNonce
        }
        let pseudorandomKey = HMAC<SHA256>.authenticationCode(for: inputKey, using: SymmetricKey(data: salt))
        let outputKey = HMAC<SHA256>.authenticationCode(for: info + Data([1]), using: SymmetricKey(data: pseudorandomKey))
        return SymmetricKey(data: outputKey)
    }

    static func encrypt(_ record: String, key: SymmetricKey, aad: Data) -> String {
        let nonce = AES.GCM.Nonce()
        let box = try! AES.GCM.seal(Data(record.utf8), using: key, nonce: nonce, authenticating: aad)
        let raw = nonce.withUnsafeBytes { Data($0) } + box.ciphertext + box.tag
        return prefix + raw.base64EncodedString()
    }

    /// Returns nil on malformed, oversized, or tampered input.
    static func decrypt(_ framed: String, key: SymmetricKey, aad: Data) -> String? {
        guard framed.hasPrefix(prefix),
              let raw = Data(base64Encoded: String(framed.dropFirst(2))), raw.count >= 28,
              let nonce = try? AES.GCM.Nonce(data: Data(raw.prefix(12))),
              let box = try? AES.GCM.SealedBox(
                nonce: nonce,
                ciphertext: Data(raw.dropFirst(12).dropLast(16)),
                tag: Data(raw.suffix(16))
              ),
              let plaintext = try? AES.GCM.open(box, using: key, authenticating: aad) else { return nil }
        return String(data: plaintext, encoding: .utf8)
    }

    /// Bootstrap records may be plaintext only before an authenticated session exists.
    static func openInbound(_ framed: String, key: SymmetricKey?, aad: Data) -> String? {
        if framed.hasPrefix(prefix) {
            guard let key else { return nil }
            return decrypt(framed, key: key, aad: aad)
        }
        return key == nil ? framed : nil
    }
}
