import Foundation

/// Content of a pairing QR, shared byte-for-byte with the Android app.
///
/// Layout (65 bytes): version(1) ‖ macStaticPublicKey(32) ‖ invitation(32).
/// Only a version, the Mac's long-term public identity, and a single-use random invitation are
/// encoded. No private key, shared key, or session key ever appears here.
enum QrPairPayload {
    static let version: UInt8 = 1
    static let keyBytes = 32
    static let invitationBytes = 32
    private static let prefix = "muninn1:"

    static func encode(macPublicKey: Data, invitation: Data) -> String {
        precondition(macPublicKey.count == keyBytes && invitation.count == invitationBytes)
        var buffer = Data(capacity: 1 + keyBytes + invitationBytes)
        buffer.append(version)
        buffer.append(macPublicKey)
        buffer.append(invitation)
        return prefix + buffer.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Returns `(macPublicKey, invitation)` or nil for malformed, wrong-version, or wrong-size QR.
    static func decode(_ text: String) -> (Data, Data)? {
        guard text.hasPrefix(prefix) else { return nil }
        let base64 = String(text.dropFirst(prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let raw = Data(base64Encoded: padded), raw.count == 1 + keyBytes + invitationBytes,
              raw.first == version else { return nil }
        let key = raw.subdata(in: 1 ..< 1 + keyBytes)
        let invitation = raw.subdata(in: 1 + keyBytes ..< raw.count)
        return (key, invitation)
    }
}
