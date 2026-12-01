import Foundation

/// A single-use pairing invitation, held only in memory on the Mac. Never advertised over BLE,
/// transmitted in plaintext, logged, or persisted.
final class PairInvitation {
    static let defaultLifetime: TimeInterval = 90
    private let clock: () -> TimeInterval

    private(set) var active: Data?
    private var expiresAt: TimeInterval = 0
    private var consumed = false

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         lifetime: TimeInterval = PairInvitation.defaultLifetime) {
        self.clock = clock
        self.lifetime = lifetime
    }

    private let lifetime: TimeInterval

    @discardableResult func open() -> Data? {
        var bytes = Data(count: QrPairPayload.invitationBytes)
        let result = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard result == errSecSuccess else { return nil }
        active = bytes
        consumed = false
        expiresAt = clock() + lifetime
        return bytes
    }

    func cancel() {
        active = nil
        consumed = false
        expiresAt = 0
    }

    /// True only when `nonce` is the currently open, unexpired, unconsumed invitation.
    func verify(_ nonce: Data) -> Bool {
        guard let current = active else { return false }
        if consumed || clock() >= expiresAt {
            active = nil
            return false
        }
        return constantTimeEqual(current, nonce)
    }

    func consume() {
        consumed = true
        active = nil
        expiresAt = 0
    }

    var isOpen: Bool { active != nil && !consumed && clock() < expiresAt }

    func expire() {
        if active != nil && clock() >= expiresAt { cancel() }
    }

    private func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}
