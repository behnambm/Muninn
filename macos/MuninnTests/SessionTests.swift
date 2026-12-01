import Foundation
import CryptoKit

private final class Store: PairStore {
    var record: PairRecord?; var fail = false
    func load() throws -> PairRecord? { if fail { throw CocoaError(.fileReadNoPermission) }; return record }
    func save(_ record: PairRecord) throws { if fail { throw CocoaError(.fileWriteNoPermission) }; self.record = record }
    var ignoreDelete = false
    func revoke() throws { if fail { throw CocoaError(.fileWriteNoPermission) }; if !ignoreDelete { record = nil } }
}
private final class Sink: TestNotificationSink { var calls = 0; func showTest() { calls += 1 } }
@main struct SessionTests {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
            if !condition() { fatalError("line \(line): \(message)") }; checks += 1
        }
        let a = UUID(), b = UUID(), store = Store(), sink = Sink(), s = Session(store: store, notifications: sink, messages: InMemoryMessageStore())
        let secret = String(repeating: "ab", count: 16), record = "PAIR " + secret + " " + Data("Google Pixel 8".utf8).base64EncodedString()
        var replies: [(UUID, String)] = []; s.send = { replies.append(($0, $1)) }
        func reply(_ peer: UUID, _ value: String) -> Bool { replies.last?.0 == peer && replies.last?.1 == value }
        s.handle("TEST", from: a); check(reply(a, "DENY") && sink.calls == 0, "unauthenticated TEST")
        s.handle(record, from: a); let first = s.prompt!; check(first.model == "Google Pixel 8" && first.central == a, "prompt identity")
        s.handle(record, from: b); check(reply(b, "BUSY"), "second central during approval")
        s.handle("TEST", from: a); check(reply(a, "DENY") && sink.calls == 0, "test while pending")
        s.disconnected(a); s.answer(first.id, accept: true); check(store.record == nil && s.active == nil, "stale approval ignored")
        s.handle(record, from: b); s.answer(s.prompt!.id, accept: false); check(reply(b, "DENY") && store.record == nil, "decline")
        s.handle(record, from: a); s.answer(s.prompt!.id, accept: true); check(reply(a, "OK") && store.record?.secret == secret, "approval persists")
        s.handle("TEST", from: a); check(reply(a, "DENY") && sink.calls == 0, "cannot test while OK is queued")
        let firstTicket = s.pendingOKID(for: a)!; s.sentOK(to: b, ticket: firstTicket); check(s.active == nil, "another peer cannot complete approval"); s.sentOK(to: a, ticket: firstTicket)
        s.handle("TEST", from: b); check(reply(b, "BUSY") && sink.calls == 0, "other central cannot send TEST")
        s.handle("TEST", from: a); check(reply(a, "DENY") && sink.calls == 0, "plaintext app record rejected after authentication")
        let firstSessionKey = RecordCipher.deriveSessionKey(tokenHex: secret, androidNonceHex: nil, macNonceHex: nil)
        let encryptedTest = RecordCipher.encrypt("TEST", key: firstSessionKey, aad: RecordCipher.aadAndroidToMac)
        s.handle(encryptedTest, from: a); check(reply(a, "RECEIVED") && sink.calls == 1, "encrypted active TEST")
        s.reset(); s.handle("TEST", from: a); check(reply(a, "DENY"), "power loss clears authentication")
        let restarted = Session(store: store, notifications: sink, messages: InMemoryMessageStore()); restarted.send = { replies.append(($0, $1)) }
        restarted.handle(record.replacingOccurrences(of: "ab", with: "aa"), from: b); check(reply(b, "DENY") && restarted.prompt == nil, "different credential rejected")
        restarted.handle(record, from: b); check(reply(b, "DENY") && restarted.active == nil && restarted.prompt == nil, "legacy raw-token reconnect is not allowed")
        restarted.revoke(); check(store.record == nil && restarted.active == nil, "revoke removes credential and active session")
        store.fail = true; let locked = Session(store: store, notifications: sink, messages: InMemoryMessageStore()); locked.send = { replies.append(($0, $1)) }; locked.handle(record, from: a); check(locked.storageError && locked.prompt == nil && reply(a, "DENY"), "locked storage fails closed")
        for bad in [record.uppercased(), "PAIR abc QQ==", "PAIR \(secret) Cg==", "PAIR \(secret) !!!!", "PAIR \(secret) /w==", "PAIR \(secret) QQ== extra"] { check(Session.parsePair(bad) == nil, "reject malformed pairing") }
        var input = RecordBuffer(), lines: [String?] = []; let wire = Data((record + "\nTEST\n").utf8)
        for i in stride(from: 0, to: wire.count, by: 20) { input.append(wire[i..<min(i+20, wire.count)]) { lines.append($0) } }
        check(lines == [record, "TEST"], "fragments reassemble and delimit records")
        input.append(Data((String(repeating: "A", count: 25000) + "TEST\nTEST\n").utf8)) { lines.append($0) }; check(Array(lines.suffix(2)) == [nil, "TEST"], "oversized line discarded, parser recovers")
        input.append(Data([0xff, 10])) { lines.append($0) }; check(lines.last! == nil, "non-ASCII input rejected")
        // Independent Python hmac vectors; guard raw-key decoding, UTF-8, role and truncation.
        let key = Data(repeating: 0xab, count: 16), android = String(repeating: "12", count: 16), mac = String(repeating: "34", count: 16)
        check(ResumeProof.tag(.client, android, mac, key: key) == "d20e0a80cd164cc2cfa14d4ca72d7081c5edd1700173a2bc35be160fa969efbc", "client vector")
        check(ResumeProof.tag(.server, android, mac, key: key) == "0f0fa4a8866a1dc7c616b581122a56c6236d5c5968defdd87134b87b35a58427", "server vector")
        check(ResumeProof.hex(ResumeProof.hint(key: key, nonce: Data(1...8))) == "0101020304050607080fd82576ea7ee8c5", "discovery hint vector")
        // AEAD session-key derivation (HKDF-SHA256) and AES-256-GCM round-trip/tamper vectors.
        let tokenHex = "000102030405060708090a0b0c0d0e0f"
        let aHex = "101112131415161718191a1b1c1d1e1f"
        let mHex = "202122232425262728292a2b2c2d2e2f"
        let sessionKey = RecordCipher.deriveSessionKey(tokenHex: tokenHex, androidNonceHex: aHex, macNonceHex: mHex)
        check(ResumeProof.hex(sessionKey.withUnsafeBytes { Data($0) }) == "3347abdbd4d09581e241029bf809e523929d15d52504fcfe08a27ef60a635321", "resume session-key vector")
        let firstKey = RecordCipher.deriveSessionKey(tokenHex: tokenHex, androidNonceHex: nil, macNonceHex: nil)
        check(ResumeProof.hex(firstKey.withUnsafeBytes { Data($0) }) == "8149e79df2d923e2ebb4e1eb4cf12728b48db67e26ea8264ac2a0ae3b55195c0", "first-pair session-key vector")
        let sealed = RecordCipher.encrypt("SMS secret", key: sessionKey, aad: RecordCipher.aadAndroidToMac)
        check(sealed.hasPrefix("E ") && RecordCipher.decrypt(sealed, key: sessionKey, aad: RecordCipher.aadAndroidToMac) == "SMS secret", "AEAD round-trip")
        check(RecordCipher.decrypt(sealed, key: sessionKey, aad: RecordCipher.aadMacToAndroid) == nil, "wrong direction AAD fails closed")
        check(RecordCipher.decrypt(sealed, key: firstKey, aad: RecordCipher.aadAndroidToMac) == nil, "wrong key fails closed")
        check(RecordCipher.openInbound(sealed, key: sessionKey, aad: RecordCipher.aadAndroidToMac) == "SMS secret", "authenticated inbound decoder accepts ciphertext")
        check(RecordCipher.openInbound("SMS cleartext", key: sessionKey, aad: RecordCipher.aadAndroidToMac) == nil, "authenticated inbound decoder rejects plaintext")
        check(RecordCipher.openInbound(sealed, key: nil, aad: RecordCipher.aadAndroidToMac) == nil, "pre-auth inbound decoder rejects encrypted app record")
        check(RecordCipher.openInbound("OK", key: nil, aad: RecordCipher.aadAndroidToMac) == "OK", "pre-auth inbound decoder permits bootstrap reply")
        let passthrough = Session(store: Store(), notifications: sink, messages: InMemoryMessageStore())
        check(passthrough.encryptOutgoing("N AAAA", to: a) == "N AAAA", "pre-framed Noise record is never double-encrypted")
        var tampered = Data(base64Encoded: String(sealed.dropFirst(2)))!; tampered[20] ^= 0xFF
        check(RecordCipher.decrypt("E " + tampered.base64EncodedString(), key: sessionKey, aad: RecordCipher.aadAndroidToMac) == nil, "tampered ciphertext fails closed")
        let durable = Store(); var t = 0.0; let secure = Session(store: durable, notifications: sink, clock: { t }, messages: InMemoryMessageStore())
        secure.send = { replies.append(($0, $1)) }; let c = UUID()
        secure.handle("PROBE " + android, from: a); check(reply(a, "UNPAIRED") && secure.prompt == nil, "unknown Mac never prompts on probe")
        check(secure.discoveryHint() == Data([0]), "unpaired hint"); check(locked.discoveryHint() == nil, "inaccessible storage fails closed")
        secure.handle(record, from: a); let expired = secure.prompt!.id; t += 60; secure.answer(expired, accept: true)
        check(secure.prompt == nil && durable.record == nil && reply(a, "DENY"), "prompt lease")
        secure.handle(record, from: b); secure.answer(secure.prompt!.id, accept: true); let lateTicket = secure.pendingOKID(for: b)!
        t += Session.handshakeLifetime; secure.sentOK(to: b, ticket: lateTicket); check(secure.active == nil, "pending OK expired")
        check(secure.discoveryHint()?.count == 17 && secure.discoveryHint() != secure.discoveryHint(), "hint nonce fresh per read")
        func challenge(_ peer: UUID) -> (mac: String, server: String, client: String) {
            secure.handle("PROBE " + android, from: peer); let parts = replies.last!.1.split(separator: " ").map(String.init)
            check(parts.count == 3 && parts[0] == "CHALLENGE" && parts[1].count == 32, "nonce format")
            check(parts[2] == ResumeProof.tag(.server, android, parts[1], key: key), "server proof")
            return (parts[1], parts[2], "RESUME " + ResumeProof.tag(.client, android, parts[1], key: key))
        }
        secure.handle("PROBE " + android.uppercased() + "G", from: a); check(reply(a,"DENY"), "invalid probe")
        let firstProof = challenge(a); secure.handle("RESUME " + firstProof.server, from: a); check(reply(a,"DENY"), "reject reflected server proof")
        secure.handle(firstProof.client, from: a); check(reply(a,"DENY"), "failed attempt consumes nonce")
        let old = challenge(a), latest = challenge(a); check(old.mac != latest.mac, "fresh server nonce")
        secure.handle(old.client, from: a); check(reply(a,"DENY"), "reprobe replaces nonce")
        let timed = challenge(a); t += Session.handshakeLifetime; secure.handle(timed.client, from: a); check(reply(a,"DENY"), "challenge expiry")
        let fromA = challenge(a); secure.handle(fromA.client, from: b); check(reply(b,"DENY"), "proof bound to peer")
        secure.handle(fromA.client, from: a); let ticketA = secure.pendingOKID(for: a)!; check(reply(a,"OK") && secure.active == nil, "proof does not authenticate before delivered OK")
        secure.handle("PING", from: a); check(reply(a,"DENY"), "unauthenticated heartbeat")
        secure.sentOK(to: a, ticket: ticketA)
        let resumeKeyA = RecordCipher.deriveSessionKey(tokenHex: secret, androidNonceHex: android, macNonceHex: fromA.mac)
        let encryptedPingA = RecordCipher.encrypt("PING", key: resumeKeyA, aad: RecordCipher.aadAndroidToMac)
        secure.handle(encryptedPingA, from: a); check(reply(a,"PONG") && sink.calls == 1, "encrypted heartbeat does not notify")
        let probeB = challenge(b); check(secure.active == a && secure.prompt == nil, "stranger probe never evicts live session or prompts")
        secure.handle(probeB.client, from: b); let ticketB = secure.pendingOKID(for: b)!; secure.sentOK(to: a, ticket: ticketA)
        check(secure.active == nil, "stale OK cannot revive previous owner"); secure.disconnected(a); secure.sentOK(to: b, ticket: ticketB)
        check(secure.active == b, "valid reconnect takes over despite missed unsubscribe"); secure.handle(probeB.client, from: c); check(reply(c,"DENY"), "no replay")
        t += 100
        let resumeKeyB = RecordCipher.deriveSessionKey(tokenHex: secret, androidNonceHex: android, macNonceHex: probeB.mac)
        secure.handle(RecordCipher.encrypt("PING", key: resumeKeyB, aad: RecordCipher.aadAndroidToMac), from: b)
        t += 100; secure.expire(); check(secure.active == b, "heartbeat renews lease")
        t += 20
        secure.handle(RecordCipher.encrypt("TEST", key: resumeKeyB, aad: RecordCipher.aadAndroidToMac), from: b)
        check(reply(b,"DENY") && secure.active == nil && secure.paired != nil, "expired session rejects ciphertext; pairing survives")
        let interrupted = challenge(c); secure.disconnected(c); secure.handle(interrupted.client, from: c); check(reply(c,"DENY"), "unsubscribe removes challenge")
        let duringSleep = challenge(a); secure.reset(); secure.handle(duringSleep.client, from: a); check(reply(a,"DENY"), "reset removes challenge")
        var ids: [UUID] = []; for _ in 0..<8 { let peer = UUID(); ids.append(peer); _ = challenge(peer) }
        secure.handle("PROBE " + android, from: c); check(reply(c,"BUSY"), "bounded competing proof state")
        t += Session.handshakeLifetime; _ = challenge(c); check(secure.prompt == nil, "expired candidate slots recovered")
        secure.revoke(); check(secure.discoveryHint() == Data([0]), "revocation clears discovery hint and proofs")

        let local = Store(), guardFlag = MemoryPruneGuard()
        let offline = Session(store: local, notifications: sink, pruneGuard: guardFlag, messages: InMemoryMessageStore())
        check(offline.revoke() && offline.revoke(), "offline prune of already unpaired Mac is idempotent")
        offline.handle(record, from: a); let stalePrompt = offline.prompt!.id
        check(offline.revoke(), "prune before approval without a saved credential")
        offline.answer(stalePrompt, accept: true); check(local.record == nil && offline.prompt == nil, "late UI approval cannot restore trust")
        offline.handle(record, from: a); offline.answer(offline.prompt!.id, accept: true)
        let queuedOK = offline.pendingOKID(for: a)!, previous = local.record
        local.fail = true
        check(!offline.revoke() && offline.prunePending && guardFlag.pending && offline.storageError, "locked Keychain deletion is not success")
        offline.sentOK(to: a, ticket: queuedOK); check(offline.active == nil && offline.paired == nil && offline.discoveryHint() == nil, "stale completion after failed deletion is inert")
        local.fail = false; offline.reloadPairing(); check(offline.storageError && local.record == previous, "normal reload cannot resurrect pending deletion")
        let relaunched = Session(store: local, notifications: sink, pruneGuard: guardFlag, messages: InMemoryMessageStore()); relaunched.send = { replies.append(($0,$1)) }
        relaunched.handle("PROBE " + android, from: a); check(reply(a,"DENY") && relaunched.discoveryHint() == nil, "failed prune remains closed after restart")
        local.ignoreDelete = true; check(!relaunched.revoke() && guardFlag.pending, "successful return without actual deletion is detected")
        local.ignoreDelete = false; check(relaunched.revoke() && !guardFlag.pending && local.record == nil && !relaunched.storageError, "explicit retry verifies deletion and unblocks receiver")
        relaunched.handle("PROBE " + android, from: a); check(reply(a,"UNPAIRED"), "previous phone has no trust after prune")
        check(sink.calls == 1, "pruning retains notification sink state")

        var fifo = NotificationFIFO(), sent = Data(), completions: [UUID] = [], calls = 0
        let long = "CHALLENGE " + mac + " " + firstProof.server
        check(fifo.enqueue(peer: a, record: long, ticket: nil, mtu: 244), "long notify enqueued")
        check(fifo.count == 6, "challenge is six chunks, no MTU assumption")
        check(fifo.enqueue(peer: a, record: "OK", ticket: ticketA, mtu: 1), "small MTU fragmented approval")
        fifo.drain(isCurrent: { _ in true }, send: { chunk in
            calls += 1; guard calls < 4 else { return false }; check(chunk.data.count <= 20,"chunk limit"); sent.append(chunk.data); return true
        }, completed: { _, t in completions.append(t) }); check(fifo.count == 6 && completions.isEmpty, "backpressure retains exact unsent chunk")
        fifo.drain(isCurrent: { _ in true }, send: { chunk in sent.append(chunk.data); return true }, completed: { _, t in completions.append(t) })
        check(String(decoding: sent, as: UTF8.self) == long + "\nOK\n" && completions == [ticketA], "all fragments in order, final OK exactly once")
        _ = fifo.enqueue(peer: a, record: "OK", ticket: ticketA, mtu: 20); _ = fifo.enqueue(peer: b, record: "OK", ticket: ticketB, mtu: 20)
        var delivered: [UUID] = []; fifo.drain(isCurrent: { $0.ticket == ticketB }, send: { delivered.append($0.peer); return true }, completed: { _, t in completions.append(t) })
        check(delivered == [b] && completions == [ticketA,ticketB], "stale ticket never handed to Bluetooth")
        for _ in 0..<128 { _ = fifo.enqueue(peer: a, record: "PONG", ticket: nil, mtu: 20) }
        check(!fifo.canReply(toLines: 1) && !fifo.enqueue(peer: b, record: long, ticket: nil, mtu: 20), "bounded queue never accepts partial oversize enqueue")
        fifo.clear(a); check(fifo.count == 0, "unsubscribe purges peer queue")
        var table = SubscriptionTable<NSObject>(); let link1 = table.replace(a, NSObject())!, link2 = table.replace(a, NSObject())!
        check(link1.fresh != link2.fresh && link2.retired == link1.fresh, "fresh session for duplicate radio identity")
        check(table.remove(a, matching: link1.fresh) == nil && table.link(id: link2.fresh) != nil, "delayed disconnect cannot remove newer generation")
        for _ in 0..<7 { _ = table.replace(UUID(), NSObject()) }; check(table.replace(b, NSObject()) == nil, "subscription cap")
        var recovery = RecoveryBackoff(); check((0..<8).map { _ in recovery.next() } == [1,2,4,8,16,30,30,30], "bounded radio retries")
        recovery.clear(); check(recovery.next() == 1, "manual/stable link resets retry delay")
        var radio = RadioGeneration(); let watchdog = radio.id; radio.invalidate(); check(!radio.accepts(watchdog), "old install timeout cannot reset new manager")
        let retry = radio.id; radio.sleep(); check(!radio.accepts(retry) && !radio.accepts(radio.id), "sleep cancels outstanding retry")
        radio.wake(); check(radio.accepts(radio.id) && !radio.accepts(retry), "wake creates fresh epoch")
        // Block request: Mac -> Android BLOCK <b64-sender>, Android -> BLOCKED / BLOCK_FAILED.
        let blockSession = Session(store: Store(), notifications: sink, messages: InMemoryMessageStore())
        var blockReplies: [(UUID, String)] = []; blockSession.send = { blockReplies.append(($0, $1)) }
        var blockResults: [(String, Bool)] = []; blockSession.blockResult = { blockResults.append(($0, $1)) }
        check(blockSession.requestBlock("09120000000") == false && blockReplies.isEmpty, "block requires an active session")
        blockSession.handle(record, from: a); blockSession.answer(blockSession.prompt!.id, accept: true)
        blockSession.sentOK(to: a, ticket: blockSession.pendingOKID(for: a)!)
        let blockKey = RecordCipher.deriveSessionKey(tokenHex: secret, androidNonceHex: nil, macNonceHex: nil)
        check(blockSession.requestBlock("09120000000") == true, "block request sent when active")
        check(blockReplies.last?.1.hasPrefix("BLOCK ") == true, "BLOCK record emitted")
        let senderB64 = String(blockReplies.last!.1.dropFirst(6))
        check(String(data: Data(base64Encoded: senderB64) ?? Data(), encoding: .utf8) == "09120000000", "block sender is base64 UTF-8")
        let encryptedBlocked = RecordCipher.encrypt("BLOCKED \(senderB64)", key: blockKey, aad: RecordCipher.aadAndroidToMac)
        blockSession.handle(encryptedBlocked, from: a)
        check(blockResults.last?.0 == "09120000000" && blockResults.last?.1 == true, "encrypted BLOCKED invokes blockResult success")
        let encryptedFailed = RecordCipher.encrypt("BLOCK_FAILED \(senderB64)", key: blockKey, aad: RecordCipher.aadAndroidToMac)
        blockSession.handle(encryptedFailed, from: a)
        check(blockResults.last?.0 == "09120000000" && blockResults.last?.1 == false, "encrypted BLOCK_FAILED invokes blockResult failure")
        print("PASS: \(checks) macOS authentication, discovery, framing and radio lifecycle checks")
    }
}
