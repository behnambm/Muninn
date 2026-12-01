package com.muninn.transport.ble

import com.muninn.pairing.*
import java.io.File
import java.util.Base64
import java.util.Properties

/** Virtual ATT link: production Kotlin and Swift protocol code, not actual radios. */
fun main(args: Array<String>) {
    val vector = Properties().apply { File(args[1]).inputStream().use { load(it) } }
    val token = vector.getProperty("token")
    val expected = ResumeHandshake(token, vector.getProperty("androidNonce"))
    expected.probe()
    check(expected.respond("CHALLENGE ${vector["macNonce"]} ${vector["serverTag"]}") == "RESUME ${vector["clientTag"]}")
    check(checkNotNull(expected.sessionKey) { "session key not derived" }.joinToString("") { "%02x".format(it) } == vector.getProperty("sessionKey")) { "resume session-key derivation" }
    check(RecordCipher.deriveSessionKey(token, null, null).joinToString("") { "%02x".format(it) } == vector.getProperty("sessionKeyFirstPair")) { "first-pair session-key derivation" }
    val hint = vector.getProperty("hint").chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    check(ResumeHint.match(token, hint)); check(!ResumeHint.match("ff".repeat(16), hint))
    println("PASS: public discovery, resume and AEAD session-key vectors")

    val mac = ProcessBuilder(args.first()).redirectError(ProcessBuilder.Redirect.INHERIT).start()
    try {
        val stream = mac.outputStream.bufferedWriter(); val replies = mac.inputStream.bufferedReader()
        val outbox = Outbox()
        var sessionKey: ByteArray? = null
        fun send(line: String) { stream.write(line); stream.newLine(); stream.flush() }
        fun air(action: String, expected: String = "READY") {
            send("AIR:$action"); check(replies.readLine() == expected) { "virtual link: $action" }
            // A link teardown also drops the authenticated session on both ends.
            if (action == "MOVE" || action == "RESTART" || action == "NEW_ADDRESS" || action == "PRUNE") sessionKey = null
        }
        fun exchange(line: String, encrypted: Boolean = false): String {
            val outLine = if (encrypted) RecordCipher.encrypt(checkNotNull(sessionKey) { "session key missing" }, RecordCipher.AAD_ANDROID_TO_MAC, line) else line
            var chunk: ByteArray? = outbox.begin(outLine)
            while (chunk != null) {
                check(chunk.size in 1..20); send(Base64.getEncoder().encodeToString(chunk))
                check(replies.readLine() == "WRITE_OK"); chunk = outbox.acknowledge()
            }
            val parser = Lines()
            while (true) {
                val packet = requireNotNull(replies.readLine())
                if (packet == "LOST") return packet
                val lines = parser.feed(Base64.getDecoder().decode(packet)); if (lines.isNotEmpty()) {
                    val wire = lines.single()
                    return RecordCipher.openInbound(sessionKey, RecordCipher.AAD_MAC_TO_ANDROID, wire) ?: wire
                }
            }
        }
        fun resume(savedToken: String = token): String {
            val handshake = ResumeHandshake(savedToken)
            val challenge = exchange(handshake.probe())
            val proof = requireNotNull(handshake.respond(challenge)) { "Swift server proof did not verify" }
            check(handshake.accept(exchange(proof))) { "Kotlin client proof did not verify" }
            sessionKey = handshake.sessionKey
            return proof
        }
        val untrustedKey = RecordCipher.deriveSessionKey(token, null, null)
        check(exchange(RecordCipher.encrypt(untrustedKey, RecordCipher.AAD_ANDROID_TO_MAC, "TEST")) == "DENY")
        check(exchange(ResumeHandshake(token).probe()) == "UNPAIRED")
        air("LOSE_REPLY")
        check(exchange(Wire.pair(token, "Muninn آزمون")) == "LOST")
        air("RESTART") // Approval committed; address and transport identity no longer match the old link.
        val wrong = ResumeHandshake("ff".repeat(16)); check(wrong.respond(exchange(wrong.probe())) == null)
        air("MOVE")
        send("AIR:HINT"); val actualHint = Base64.getDecoder().decode(replies.readLine())
        check(ResumeHint.match(token, actualHint))
        send("AIR:HINT"); val nextHint = Base64.getDecoder().decode(replies.readLine())
        check(!actualHint.contentEquals(nextHint) && ResumeHint.match(token, nextHint))
        val previousProof = resume(); check(exchange("TEST", encrypted = true) == "RECEIVED")
        check(exchange("TEST", encrypted = false) == "DENY") { "plaintext app record must not downgrade an authenticated session" }
        air("COUNTS", "1 1")
        air("NEW_ADDRESS"); resume() // Missing unsubscribe on the Mac must not strand the rightful phone.
        check(exchange("PING", encrypted = true) == "PONG"); air("COUNTS", "1 1")
        air("RESTART")
        check(exchange(previousProof) != "OK") // A captured reply is not a fresh handshake.
        check(exchange("TEST") != "RECEIVED")
        air("MOVE"); resume(); check(exchange("TEST", encrypted = true) == "RECEIVED"); air("COUNTS", "1 2")
        repeat(12) { round ->
            air(if (round % 2 == 0) "MOVE" else "RESTART")
            resume(); check(exchange("PING", encrypted = true) == "PONG")
        }
        air("COUNTS", "1 2") // twelve new links, zero new approvals or duplicate notifications.
        val phoneStore = object : PeerStore {
            var peer: Peer? = Peer("AA:BB:CC:DD:EE:FF", "Mac", token)
            override fun get() = peer
            override fun put(peer: Peer) { this.peer = peer }
            override fun forget() { peer = null }
        }
        val journal = object : PruneJournal {
            var flag = false
            override fun pending() = flag
            override fun begin() { flag = true }
            override fun finish() { flag = false }
        }
        val pruner = PruneConnection(phoneStore, journal)
        air("MOVE") // No live application session; both actions must be independent.
        repeat(2) { pruner.run {}; air("PRUNE") }
        check(phoneStore.get() == null && !pruner.interrupted())
        air("RESTART"); check(exchange("TEST") != "RECEIVED")
        check(exchange(ResumeHandshake(token).probe()) == "UNPAIRED")
        send("AIR:HINT"); check(Base64.getDecoder().decode(replies.readLine()).contentEquals(byteArrayOf(0)))
        val freshPairing = PairingRecovery(phoneStore)
        val pending = freshPairing.prepare("AA:BB:CC:DD:EE:FF", "Mac", Wire::newToken)
        val newKey = pending.token; check(newKey != token)
        check(exchange(Wire.pair(newKey, "Muninn آزمون")) == "OK"); sessionKey = RecordCipher.deriveSessionKey(newKey, null, null); air("COUNTS", "2 2")
        check(!freshPairing.confirm(pending, pending.address, pending.name).provisional)
        air("MOVE"); val obsolete = ResumeHandshake(token)
        check(obsolete.respond(exchange(obsolete.probe())) == null)
        air("MOVE"); resume(newKey); check(exchange("TEST", encrypted = true) == "RECEIVED"); air("COUNTS", "2 3")
        // Real SMS: ACK on insert, ACK on duplicate (no second notify), REJECT on malformed.
        val smsId = java.util.UUID.randomUUID().toString()
        val smsPayload = SmsPayload(smsId, "Bank", "Your verification code is 482913", System.currentTimeMillis() / 1000, true, "482913")
        check(exchange(Wire.sms(smsPayload), encrypted = true) == "ACK $smsId")
        check(exchange(Wire.sms(smsPayload), encrypted = true) == "ACK $smsId") // duplicate → acknowledged, not re-notified
        air("SMS_COUNT", "1 1") // one sink call + one persisted row
        check(exchange("SMS notbase64!", encrypted = true) == "REJECT 00000000-0000-0000-0000-000000000000 INVALID")
        check(Wire.parseAck("ACK $smsId") == smsId)
        check(Wire.parseReject("REJECT $smsId OVERSIZE") == SmsReject(smsId, "OVERSIZE"))
        println("PASS: prune twice → unpaired after restart → fresh approval → old key rejected → new pairing sends test")
        println("PASS: SMS delivered → ACK → duplicate dedup → malformed REJECT")
        stream.close(); check(mac.waitFor() == 0)
        println("PASS: lost pairing OK → restart + changed peer → skip wrong key → authenticated resume → test → replay rejected → second reconnect without re-pairing")
    } finally { mac.destroyForcibly() }
}
