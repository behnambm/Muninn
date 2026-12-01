import Foundation
import MuninnNoise

/// End-to-end smoke test for the macOS responder coordinator against the real Rust Noise bridge.
/// Exercises QR key pinning, invitation verification, approval/deny, wrong-peer rejection,
/// reconnect without re-pairing, and encrypted application transport.
@main struct MacPairingSmoke {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
            if !condition() { fatalError("line \(line): \(message)") }; checks += 1
        }

        let prologue = PairingProtocol.prologueData
        let macIdentity = try! NoiseIdentity.generate()
        let phoneIdentity = try! NoiseIdentity.generate()

        func phone(macKey: Data? = nil) throws -> NoiseSession {
            try NoiseSession(role: .initiator, localPrivate: phoneIdentity.privateKey,
                             remotePublic: macKey ?? macIdentity.publicKey, prologue: prologue)
        }

        func drive(_ mac: MacPairing, _ phone: NoiseSession, invitation: Data? = nil) throws -> Data? {
            let msg1 = try phone.writeHandshake(payload: Data())
            _ = mac.onMessage(msg1) // returns msg2 ignored here; step manually below
            return nil
        }

        // 1. Full first pair: invitation verified, approval encrypted, SMS transport works.
        let invite1 = PairInvitation()
        let nonce1 = invite1.open()!
        let mac1 = MacPairing(identityPrivateKey: macIdentity.privateKey,
                              identityPublicKey: macIdentity.publicKey, invitation: invite1)
        let phone1 = try! phone()
        let msg1 = try! phone1.writeHandshake(payload: Data())
        let msg2 = mac1.onMessage(msg1)!
        check(try! phone1.readHandshake(message: msg2).isEmpty, "phone authenticates Mac ephemeral")
        let msg3 = try! phone1.writeHandshake(payload: nonce1)
        check(phone1.finish(), "phone enters transport after its final handshake message")
        check(mac1.onMessage(msg3) == nil, "no frame until the user approves")
        check(mac1.state == .pendingApproval, "invitation verified -> approval pending")
        let approveFrame = mac1.approve()!
        let phoneReceived = try! phone1.readTransport(ciphertext: approveFrame)
        check(String(decoding: phoneReceived, as: UTF8.self) == PairingProtocol.approve, "approval delivered encrypted")
        check(phone1.remoteStatic() == macIdentity.publicKey, "phone pins the exact QR Mac key")

        let sms = Data("SMS test body".utf8)
        let smsCipher = try! phone1.writeTransport(plaintext: sms)
        check(mac1.decrypt(smsCipher) == sms, "encrypted SMS round-trips after approval")

        // 2. Wrong nearby Mac is rejected during the handshake.
        let otherMac = try! NoiseIdentity.generate()
        let invite2 = PairInvitation()
        _ = invite2.open()
        let mac2 = MacPairing(identityPrivateKey: otherMac.privateKey,
                              identityPublicKey: otherMac.publicKey, invitation: invite2)
        let phone2 = try! phone() // pinned to macIdentity, not otherMac
        let m1 = try! phone2.writeHandshake(payload: Data())
        check(mac2.onMessage(m1) == nil && mac2.state == .failed, "wrong peer rejected without crash")

        // 3. Decline invalidates the invitation.
        let invite3 = PairInvitation()
        let nonce3 = invite3.open()!
        let mac3 = MacPairing(identityPrivateKey: macIdentity.privateKey,
                              identityPublicKey: macIdentity.publicKey, invitation: invite3)
        let phone3 = try! phone()
        let p1 = try! phone3.writeHandshake(payload: Data())
        let p2 = mac3.onMessage(p1)!
        _ = try! phone3.readHandshake(message: p2)
        let p3 = try! phone3.writeHandshake(payload: nonce3)
        check(phone3.finish(), "phone enters transport after message 3")
        check(mac3.onMessage(p3) == nil && mac3.state == .pendingApproval, "decline scenario prompts first")
        let denyFrame = mac3.decline()!
        check(String(decoding: try! phone3.readTransport(ciphertext: denyFrame), as: UTF8.self) == PairingProtocol.deny, "decline emits encrypted DENY")
        check(!invite3.isOpen, "decline invalidates the invitation")

        // 4. Reconnect with a saved peer needs no invitation and no approval.
        let invite4 = PairInvitation()
        let mac4 = MacPairing(identityPrivateKey: macIdentity.privateKey,
                              identityPublicKey: macIdentity.publicKey, invitation: invite4,
                              savedPeerKey: phoneIdentity.publicKey)
        let phone4 = try! phone()
        let r1 = try! phone4.writeHandshake(payload: Data())
        let r2 = mac4.onMessage(r1)!
        _ = try! phone4.readHandshake(message: r2)
        let r3 = try! phone4.writeHandshake(payload: Data()) // reconnect sends no invitation
        check(phone4.finish(), "reconnect phone enters transport")
        let readyFrame = mac4.onMessage(r3)!
        check(String(decoding: try! phone4.readTransport(ciphertext: readyFrame), as: UTF8.self) == PairingProtocol.ready, "reconnect emits READY without re-pairing")
        check(mac4.state == .approved, "saved peer reconnects authenticated")

        // 5. A reused/expired invitation is rejected.
        let invite5 = PairInvitation()
        let nonce5 = invite5.open()!
        invite5.consume() // already used
        let mac5 = MacPairing(identityPrivateKey: macIdentity.privateKey,
                              identityPublicKey: macIdentity.publicKey, invitation: invite5)
        let phone5 = try! phone()
        let q1 = try! phone5.writeHandshake(payload: Data())
        let q2 = mac5.onMessage(q1)!
        _ = try! phone5.readHandshake(message: q2)
        let q3 = try! phone5.writeHandshake(payload: nonce5)
        check(phone5.finish(), "reused-invitation phone enters transport")
        let rejectedFrame = mac5.onMessage(q3)!
        check(String(decoding: try! phone5.readTransport(ciphertext: rejectedFrame), as: UTF8.self) == PairingProtocol.deny, "reused invitation rejected")

        print("PASS: \(checks) macOS responder pairing, approval, reconnect, and rejection checks")
    }
}
