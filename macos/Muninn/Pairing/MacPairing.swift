import Foundation

/// macOS (responder) side of QR-verified pairing. Verifies the invitation, authenticates the
/// phone's static identity, and requires explicit approval before the phone may send SMS.
final class MacPairing {
    enum State { case idle, handshake, pendingApproval, approved, denied, failed }

    let identityPrivateKey: Data
    let identityPublicKey: Data
    private let invitation: PairInvitation
    private var session: NoiseSession?
    private var handshakeFinished = false
    private var sentMessage2 = false
    private var pendingPeerKey: Data?

    private(set) var state: State = .idle
    var savedPeerKey: Data?

    /// Invoked on first pair once the handshake and invitation are verified; the peer key is the
    /// authenticated Android static identity.
    var onApprovalRequested: ((Data) -> Void)?

    init(identityPrivateKey: Data, identityPublicKey: Data, invitation: PairInvitation,
         savedPeerKey: Data? = nil) {
        self.identityPrivateKey = identityPrivateKey
        self.identityPublicKey = identityPublicKey
        self.invitation = invitation
        self.savedPeerKey = savedPeerKey
    }

    func reset() {
        session?.close()
        session = nil
        handshakeFinished = false
        sentMessage2 = false
        pendingPeerKey = nil
        state = .idle
    }

    /// Advance with one incoming Noise message. Returns an outgoing Noise message, or nil.
    func onMessage(_ incoming: Data) -> Data? {
        if session == nil {
            guard let responder = try? NoiseSession(role: .responder, localPrivate: identityPrivateKey,
                                                   remotePublic: nil, prologue: PairingProtocol.prologueData) else {
                state = .failed; return nil
            }
            session = responder
            state = .handshake
        }
        let s = session!
        do {
            if !handshakeFinished {
                if !sentMessage2 {
                    // XK message 1 from Android: only the ephemeral key (safe in the clear).
                    _ = try s.readHandshake(message: incoming)
                    let msg2 = try s.writeHandshake(payload: Data())
                    sentMessage2 = true
                    return msg2
                }
                // XK message 3 authenticates the phone's static key and carries the invitation payload.
                let payload = try s.readHandshake(message: incoming)
                handshakeFinished = true
                guard s.finish(), let peerKey = s.remoteStatic() else { state = .failed; return nil }

                if invitation.verify(payload) {
                    // A new pairing needs explicit approval; never replace an existing peer silently.
                    if let saved = savedPeerKey, saved != peerKey {
                        state = .denied
                        return appRecord(PairingProtocol.deny)
                    }
                    pendingPeerKey = peerKey
                    state = .pendingApproval
                    onApprovalRequested?(peerKey)
                    return nil
                }
                if let saved = savedPeerKey, saved == peerKey {
                    // Known peer reconnecting after a lost approval reply: no new pairing.
                    state = .approved
                    return appRecord(PairingProtocol.ready)
                }
                state = .denied
                return appRecord(PairingProtocol.deny)
            }
            // Transport phase: application records arrive encrypted; return nil (handled by caller).
            _ = try s.readTransport(ciphertext: incoming)
            return nil
        } catch {
            // A wrong or malicious peer must not crash the receiver; fail closed.
            state = .failed
            return nil
        }
    }

    /// Encrypt an application record into a raw Noise transport frame for the authenticated peer.
    func appRecord(_ text: String) -> Data? {
        encrypt(Data(text.utf8))
    }

    /// Encrypt one application record for the authenticated peer (returns raw Noise ciphertext).
    func encrypt(_ plaintext: Data) -> Data? {
        guard handshakeFinished, let session else { return nil }
        return try? session.writeTransport(plaintext: plaintext)
    }

    func decrypt(_ ciphertext: Data) -> Data? {
        guard handshakeFinished, let session else { return nil }
        return try? session.readTransport(ciphertext: ciphertext)
    }

    /// Approve the pending phone and confirm over the encrypted channel. Returns the APPROVE frame.
    @discardableResult func approve() -> Data? {
        guard state == .pendingApproval, let peerKey = pendingPeerKey else { return nil }
        savedPeerKey = peerKey
        invitation.consume()
        state = .approved
        return appRecord(PairingProtocol.approve)
    }

    /// Decline and invalidate the invitation. Returns the DENY frame.
    @discardableResult func decline() -> Data? {
        invitation.cancel()
        state = .denied
        return appRecord(PairingProtocol.deny)
    }

    func close() { reset() }
}
