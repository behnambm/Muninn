import Foundation

/// Framing and record vocabulary for QR-verified Noise pairing, shared with the Android app.
enum PairingProtocol {
    static let framePrefix = "N "
    static let prologue = "muninn-pairing-v1"
    static var prologueData: Data { Data(prologue.utf8) }

    static let approve = "APPROVE"
    static let deny = "DENY"
    static let ready = "READY"

    static func frame(_ noiseMessage: Data) -> String {
        framePrefix + noiseMessage.base64EncodedString()
    }

    /// Returns the Noise message bytes, or nil for a non-Noise or malformed frame.
    static func unframe(_ record: String) -> Data? {
        guard record.hasPrefix(framePrefix) else { return nil }
        return Data(base64Encoded: String(record.dropFirst(framePrefix.count)))
    }
}
