import Foundation

@main struct NoisePairingTests {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
            if !condition() { fatalError("line \(line): \(message)") }; checks += 1
        }

        // Shared QR payload vector: identical bytes/text to the Kotlin test.
        let macKey = Data((0..<32).map { UInt8($0) })
        let invitation = Data((0..<32).map { UInt8($0 + 32) })
        let text = QrPairPayload.encode(macPublicKey: macKey, invitation: invitation)
        check(text == "muninn1:AQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8", "QR vector matches Kotlin")
        if let (key, inv) = QrPairPayload.decode(text) {
            check(key == macKey && inv == invitation, "QR round-trip")
        } else { check(false, "QR decode") }
        check(QrPairPayload.decode("muninn0:" + String(text.dropFirst("muninn1:".count))) == nil, "wrong version rejected")
        check(QrPairPayload.decode("other:" + String(text.dropFirst("muninn1:".count))) == nil, "wrong prefix rejected")
        check(QrPairPayload.decode("muninn1:AAAA") == nil, "short payload rejected")

        // Invitation single-use, expiry, cancel.
        var t: TimeInterval = 0
        let invite = PairInvitation(clock: { t })
        let nonce = invite.open()!
        check(invite.isOpen && invite.verify(nonce), "open invitation verifies")
        check(!invite.verify(Data(count: 32)), "wrong nonce rejected")
        invite.consume()
        check(!invite.verify(nonce) && !invite.isOpen, "consumed invitation is single-use")
        _ = invite.open(); t = PairInvitation.defaultLifetime
        check(!invite.verify(nonce), "expired invitation rejected")
        _ = invite.open(); invite.cancel()
        check(!invite.isOpen, "cancelled invitation closed")

        // Noise framing.
        let framed = PairingProtocol.frame(Data([1, 2, 3, 4]))
        check(framed.hasPrefix("N "), "noise frame prefix")
        check(PairingProtocol.unframe(framed) == Data([1, 2, 3, 4]), "noise frame round-trip")
        check(PairingProtocol.unframe("E AAAA") == nil, "legacy encrypted frame is not a Noise frame")
        check(PairingProtocol.unframe("PAIR token") == nil, "legacy plaintext frame is not a Noise frame")

        print("PASS: \(checks) QR payload, invitation, and Noise framing checks")
    }
}
