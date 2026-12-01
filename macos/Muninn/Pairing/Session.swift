import Foundation
import CryptoKit

/// The text nonce and role are authenticated verbatim; the saved key is decoded, not UTF-8 hex.
enum ResumeProof {
    enum Role: String { case server, client }
    static func bytes(_ hex: Substring, count: Int) -> Data? {
        let ascii = Array(hex.utf8)
        guard ascii.count == count * 2 else { return nil }
        func nibble(_ b: UInt8) -> UInt8? { switch b { case 48...57: return b-48; case 97...102: return b-87; default: return nil } }
        var result = Data(); result.reserveCapacity(count)
        for i in stride(from: 0, to: ascii.count, by: 2) {
            guard let hi = nibble(ascii[i]), let lo = nibble(ascii[i+1]) else { return nil }; result.append(hi * 16 + lo)
        }
        return result
    }
    static func hex<D: Sequence>(_ data: D) -> String where D.Element == UInt8 { data.map { String(format: "%02x", $0) }.joined() }
    static func nonce() -> String { SymmetricKey(size: .bits128).withUnsafeBytes { hex($0) } }
    static func input(_ role: Role, _ android: String, _ mac: String) -> Data { Data("muninn-resume-v1|\(role.rawValue)|\(android)|\(mac)".utf8) }
    static func tag(_ role: Role, _ android: String, _ mac: String, key: Data) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: input(role, android, mac), using: SymmetricKey(data: key)))
    }
    /// A fresh unlinkable discovery hint avoids bonding unrelated Macs. Never grants authorization.
    static func hint(key: Data, nonce: Data) -> Data {
        precondition(nonce.count == 8)
        let tag = HMAC<SHA256>.authenticationCode(for: Data(("muninn-hint-v1|" + hex(nonce)).utf8), using: SymmetricKey(data: key))
        return Data([1]) + nonce + Data(tag.prefix(8))
    }
    static func verifyClient(_ tag: Substring, android: String, mac: String, key: Data) -> Bool {
        guard let raw = bytes(tag, count: 32) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(raw, authenticating: input(.client, android, mac), using: SymmetricKey(data: key))
    }
}

/// Application-layer AEAD for the post-authentication BLE session.
/// AES-256-GCM with a per-session key derived from the pairing secret and resume nonces via
/// HKDF-SHA256. Direction-bound AAD prevents a frame from one side being reflected as valid for the
/// other. Wire form: `E <base64( nonce12 || ciphertext || tag16 )>`.
enum RecordCipher {
    static let prefix = "E "
    static let aadAndroidToMac = Data("muninn-record-v1|android->mac".utf8)
    static let aadMacToAndroid = Data("muninn-record-v1|mac->android".utf8)
    private static let info = Data("muninn-session-v1".utf8)

    /// Resume supplies both nonces; first pairing supplies neither (salt is 32 zero bytes).
    static func deriveSessionKey(tokenHex: String, androidNonceHex: String?, macNonceHex: String?) -> SymmetricKey {
        guard let ikm = ResumeProof.bytes(Substring(tokenHex), count: 16) else { return SymmetricKey(size: .bits256) }
        var salt = Data(count: 32)
        if let a = androidNonceHex, let m = macNonceHex,
           let aBytes = ResumeProof.bytes(Substring(a), count: 16),
           let mBytes = ResumeProof.bytes(Substring(m), count: 16) {
            salt = mBytes + aBytes
        }
        let prk = HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: salt))
        let okm = HMAC<SHA256>.authenticationCode(for: info + Data([1]), using: SymmetricKey(data: prk))
        return SymmetricKey(data: okm)
    }

    static func encrypt(_ record: String, key: SymmetricKey, aad: Data) -> String {
        let nonce = AES.GCM.Nonce() // fresh random 96-bit nonce
        let box = try! AES.GCM.seal(Data(record.utf8), using: key, nonce: nonce, authenticating: aad)
        let raw = nonce.withUnsafeBytes { Data($0) } + box.ciphertext + box.tag
        return prefix + raw.base64EncodedString()
    }

    /// Returns nil on any malformed, oversized, or tampered input (never throws).
    static func decrypt(_ framed: String, key: SymmetricKey, aad: Data) -> String? {
        guard framed.hasPrefix(prefix) else { return nil }
        guard let raw = Data(base64Encoded: String(framed.dropFirst(prefix.count))), raw.count >= 28 else { return nil }
        guard let nonce = try? AES.GCM.Nonce(data: Data(raw.prefix(12))),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: Data(raw.dropFirst(12).dropLast(16)), tag: Data(raw.suffix(16))),
              let plain = try? AES.GCM.open(box, using: key, authenticating: aad) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    /// Bootstrap records may be plaintext only before an authenticated session exists.
    static func openInbound(_ framed: String, key: SymmetricKey?, aad: Data) -> String? {
        if framed.hasPrefix(prefix) { guard let key else { return nil }; return decrypt(framed, key: key, aad: aad) }
        return key == nil ? framed : nil
    }
}

struct PairRecord: Codable, Equatable {
    let secret: String
    let model: String
}
protocol PairStore {
    func load() throws -> PairRecord?
    func save(_ record: PairRecord) throws
    func revoke() throws
}
/// This flag contains no credential. It prevents an interrupted deletion from restoring trust.
protocol PruneGuard: AnyObject {
    var pending: Bool { get }
    func setPending(_ value: Bool) throws
}
final class MemoryPruneGuard: PruneGuard {
    private(set) var pending = false
    func setPending(_ value: Bool) throws { pending = value }
}
protocol TestNotificationSink { func showTest() }

/// A received SMS, persisted on the Mac before the ACK. Contents must never be logged.
struct SmsMessage: Codable, Identifiable, Equatable {
    let id: String
    let sender: String
    let body: String
    let receivedAt: Int64
    let deliveredAt: Int64
    let isOtp: Bool
    let otpCode: String?
}
protocol SmsSink { func show(_ message: SmsMessage) }
protocol MessageStore {
    func insert(_ m: SmsMessage) throws -> Bool
    func fetch(otpOnly: Bool, query: String?) throws -> [SmsMessage]
    func delete(id: String) throws
    func clearAll() throws
}
/// In-memory store for tests and the interop harness; not used by the shipping app.
final class InMemoryMessageStore: MessageStore {
    private var rows: [String: SmsMessage] = [:]
    func insert(_ m: SmsMessage) throws -> Bool {
        if rows[m.id] != nil { return false }
        rows[m.id] = m; return true
    }
    func fetch(otpOnly: Bool, query: String?) throws -> [SmsMessage] {
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rows.values.sorted { $0.deliveredAt > $1.deliveredAt }.filter { m in
            if otpOnly && !m.isOtp { return false }
            if let q, !q.isEmpty {
                if !m.sender.lowercased().contains(q) && !m.body.lowercased().contains(q) { return false }
            }
            return true
        }
    }
    func delete(id: String) throws { rows.removeValue(forKey: id) }
    func clearAll() throws { rows.removeAll() }
}

struct PairPrompt: Identifiable {
    let id = UUID()
    let central: UUID
    let model: String
}

/// Single-threaded session coordinator. A subscription alone never authenticates a central.
final class Session {
    // Only static reason codes may cross this boundary. Never pass wire fields or error descriptions.
    private let trace: (StaticString, UUID?, Int?) -> Void
    private let store: PairStore
    private let notifications: TestNotificationSink
    private let messages: MessageStore
    private let smsSink: SmsSink?
    private(set) var paired: PairRecord?
    private(set) var active: UUID?
    private struct Challenge { let android: String; let mac: String; let expires: TimeInterval }
    private struct Approval { let peer: UUID; let ticket: UUID; let expires: TimeInterval; let key: SymmetricKey }
    private var challenges: [UUID: Challenge] = [:]
    private var awaitingOK: Approval?
    private var activeKey: SymmetricKey?
    private let clock: () -> TimeInterval
    private var promptExpires: TimeInterval = 0, activeExpires: TimeInterval = 0
    private var expiredPeer: UUID?
    static let idleLease: TimeInterval = 120
    static let handshakeLifetime: TimeInterval = 20
    func pendingOKID(for peer: UUID) -> UUID? {
        guard let ack = awaitingOK, ack.peer == peer, clock() < ack.expires else { return nil }; return ack.ticket
    }
    // Only completion of this exact approval's final transport chunk can authenticate the link.
    func sentOK(to peer: UUID, ticket: UUID) {
        guard pendingOKID(for: peer) == ticket else { return }; trace("session.verified", peer, nil)
        activeKey = awaitingOK?.key; awaitingOK = nil; expiredPeer = nil; active = peer; activeExpires = clock() + Self.idleLease; changed()
    }
    private func approve(_ peer: UUID, key: SymmetricKey) {
        active = nil; awaitingOK = Approval(peer: peer, ticket: UUID(), expires: clock() + Self.handshakeLifetime, key: key); send(peer, "OK")
    }
    func expire() {
        let now = clock(); for (id, c) in challenges where now >= c.expires { trace("resume.challenge_timeout", id, nil) }; challenges = challenges.filter { now < $0.value.expires }
        if let peer = active, now >= activeExpires { expiredPeer = peer; active = nil; activeKey = nil; trace("session.lease_expired", peer, nil); changed() }
        if let ack = awaitingOK, now >= ack.expires { trace("session.ok_timeout", ack.peer, nil); awaitingOK = nil; changed() }
        if let old = prompt, now >= promptExpires { trace("approval.timeout", old.central, nil); prompt = nil; candidate = nil; send(old.central, "DENY"); changed() }
    }
    private(set) var prompt: PairPrompt?
    private var candidate: PairRecord?
    private(set) var storageError = false
    var send: (UUID, String) -> Void = { _, _ in }
    var changed: () -> Void = {}
    /// Called with `(sender, success)` when Android replies to a block request with BLOCKED/BLOCK_FAILED.
    var blockResult: (String, Bool) -> Void = { _, _ in }

    // QR-verified Noise pairing (parallel to the legacy `PAIR`/`PROBE`/`RESUME` flow).
    private let noiseKeychain = NoiseKeychainStore()
    private var noiseInvitation: PairInvitation?
    private var noisePairing: MacPairing?
    private var noisePeer: UUID?
    private(set) var noiseIdentity: NoiseKeychainStore.Identity?
    private(set) var noiseState: MacPairing.State = .idle
    /// Invoked when a first-pair handshake is verified and the Mac must show the requesting phone.
    var noiseApprovalRequested: ((Data) -> Void)?

    var noiseActive: Bool { noisePairing?.state == .approved && noisePeer != nil }

    /// Opens a fresh QR invitation and returns the QR text, or nil on identity/storage failure.
    func beginNoisePairing() -> String? {
        cancelNoisePairing()
        do {
            let identity = try noiseKeychain.loadOrCreateIdentity()
            let invitation = PairInvitation()
            guard let nonce = invitation.open() else { return nil }
            let savedPeer = try noiseKeychain.loadSavedPeer()
            noiseIdentity = identity
            noiseInvitation = invitation
            noisePeer = nil
            noisePairing = MacPairing(identityPrivateKey: identity.privateKey,
                                      identityPublicKey: identity.publicKey,
                                      invitation: invitation, savedPeerKey: savedPeer)
            noisePairing?.onApprovalRequested = { [weak self] _ in self?.changed() }
            noiseState = .handshake
            return QrPairPayload.encode(macPublicKey: identity.publicKey, invitation: nonce)
        } catch {
            trace("noise.identity_failed", nil, (error as NSError).code)
            return nil
        }
    }

    func cancelNoisePairing() {
        noiseInvitation?.cancel()
        noisePairing?.close()
        noiseInvitation = nil; noisePairing = nil; noisePeer = nil; noiseState = .idle
        changed()
    }

    func approveNoisePairing() {
        guard let pairing = noisePairing, let peer = noisePeer, let frame = pairing.approve() else { return }
        if let key = pairing.savedPeerKey { try? noiseKeychain.saveSavedPeer(key) }
        noiseState = pairing.state
        send(peer, PairingProtocol.frame(frame))
        changed()
    }

    func declineNoisePairing() {
        guard let pairing = noisePairing, let peer = noisePeer, let frame = pairing.decline() else { return }
        noiseState = pairing.state
        send(peer, PairingProtocol.frame(frame))
        changed()
    }

    private func handleNoise(_ message: Data, from peer: UUID) {
        guard let pairing = noisePairing else { trace("noise.no_invitation", peer, nil); return }
        if noisePeer == nil { noisePeer = peer }
        guard noisePeer == peer else { trace("noise.other_peer", peer, nil); return }
        if let frame = pairing.onMessage(message) { send(peer, PairingProtocol.frame(frame)) }
        noiseState = pairing.state
    }

    /// Route an application record decrypted from the Noise transport (SMS, block, heartbeat).
    private func handleNoiseAppRecord(_ line: String, from peer: UUID) {
        if line.hasPrefix("SMS ") { handleSms(line, from: peer); return }
        if line.hasPrefix("BLOCKED ") || line.hasPrefix("BLOCK_FAILED ") { handleBlockResult(line, from: peer); return }
        if line == "PING" { send(peer, "PONG"); return }
        if line == "TEST" { notifications.showTest(); send(peer, "RECEIVED"); return }
        trace("noise.unknown_record", peer, nil)
    }


    /// Ask the active Android peer to add an EXACT sender block rule. Returns false when there is
    /// no authenticated session to carry the request.
    func requestBlock(_ sender: String) -> Bool {
        let peer = active ?? (noisePairing?.state == .approved ? noisePeer : nil)
        guard let peer, !sender.isEmpty else { return false }
        send(peer, "BLOCK " + Data(sender.utf8).base64EncodedString())
        trace("block.requested", peer, nil)
        return true
    }

    /// Encrypts an outgoing record once the session is authenticated; returns nil (caller sends
    /// plaintext) for the pre-auth OK/CHALLENGE and for any record sent before the key exists.
    /// A QR-paired Noise session encrypts application records with Noise transport instead.
    func encryptOutgoing(_ record: String, to peer: UUID) -> String? {
        // Pre-framed Noise messages (handshake / approval / deny / ready) are already ciphertext;
        // never double-encrypt them.
        if record.hasPrefix(PairingProtocol.framePrefix) { return record }
        if let pairing = noisePairing, noisePeer == peer, pairing.state == .approved,
           let frame = pairing.encrypt(Data(record.utf8)) {
            return PairingProtocol.frame(frame)
        }
        guard active == peer, let key = activeKey else { return nil }
        return RecordCipher.encrypt(record, key: key, aad: RecordCipher.aadMacToAndroid)
    }

    /// Authenticated links accept only encrypted records. Bootstrap plaintext is handled only before
    /// this peer has an active session; an `E` frame without a session key is always rejected.
    private func decryptIncoming(_ line: String, from peer: UUID) -> String? {
        let key = active == peer ? activeKey : nil
        guard let plain = RecordCipher.openInbound(line, key: key, aad: RecordCipher.aadAndroidToMac) else {
            trace("record.auth_failed", peer, nil); send(peer, "DENY"); return nil
        }
        return plain
    }

    private let pruneGuard: PruneGuard
    private(set) var prunePending: Bool
    init(store: PairStore, notifications: TestNotificationSink, pruneGuard: PruneGuard = MemoryPruneGuard(), trace: @escaping (StaticString, UUID?, Int?) -> Void = { _, _, _ in }, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, messages: MessageStore = InMemoryMessageStore(), smsSink: SmsSink? = nil) {
        self.store = store; self.notifications = notifications; self.clock = clock; self.trace = trace
        self.pruneGuard = pruneGuard; self.prunePending = pruneGuard.pending
        self.messages = messages; self.smsSink = smsSink
        reloadPairing()
    }
    func reloadPairing() {
        guard !prunePending else { trace("keychain.prune_pending", nil, nil); paired = nil; storageError = true; changed(); return }
        do {
            let stored = try store.load()
            if let stored, ResumeProof.bytes(stored.secret[...], count: 16) == nil { throw CocoaError(.coderReadCorrupt) }
            paired = stored; storageError = false; trace(stored == nil ? "keychain.unpaired" : "keychain.paired", nil, nil)
        } catch { paired = nil; storageError = true; trace("keychain.load_failed", nil, (error as NSError).code) }
        changed()
    }
    func discoveryHint() -> Data? {
        guard !storageError else { return nil }; guard let paired else { return Data([0]) }
        guard let key = ResumeProof.bytes(paired.secret[...], count: 16) else { return nil }
        let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0.prefix(8)) }
        return ResumeProof.hint(key: key, nonce: nonce)
    }
    func handle(_ line: String, from peer: UUID) {
        defer { changed() }
        expire()
        if line.hasPrefix(PairingProtocol.framePrefix) {
            guard let message = PairingProtocol.unframe(line) else { trace("noise.malformed", peer, nil); return }
            if let pairing = noisePairing, noisePeer == peer, pairing.state == .approved {
                guard let plain = pairing.decrypt(message), let text = String(data: plain, encoding: .utf8) else {
                    trace("record.auth_failed", peer, nil); return
                }
                handleNoiseAppRecord(text, from: peer)
            } else {
                handleNoise(message, from: peer)
            }
            return
        }
        // A peer engaged in a Noise pairing must not send plaintext/legacy records on the same link.
        if noisePairing != nil, noisePeer == peer {
            trace("record.auth_failed", peer, nil); return
        }
        guard let line = decryptIncoming(line, from: peer) else { return }
        if storageError { trace("session.storage_unavailable", peer, nil); send(peer, "DENY"); return }
        if line.hasPrefix("SMS ") { handleSms(line, from: peer); return }
        if line.hasPrefix("BLOCKED ") || line.hasPrefix("BLOCK_FAILED ") { handleBlockResult(line, from: peer); return }
        if line.hasPrefix("PROBE ") {
            let raw = line.dropFirst(6)
            guard ResumeProof.bytes(raw, count: 16) != nil else { trace("resume.invalid_probe", peer, nil); challenges[peer] = nil; send(peer, "DENY"); return }
            guard let paired else { trace("resume.no_pairing", peer, nil); send(peer, "UNPAIRED"); return }
            guard let key = ResumeProof.bytes(paired.secret[...], count: 16) else { send(peer, "DENY"); return }
            guard challenges[peer] != nil || challenges.count < 8 else { trace("resume.challenge_capacity", peer, nil); send(peer, "BUSY"); return }
            // The old authenticated phone remains usable while strangers merely probe.
            if active == peer { active = nil; activeKey = nil }; if awaitingOK?.peer == peer { awaitingOK = nil }
            let android = String(raw), mac = ResumeProof.nonce()
            challenges[peer] = Challenge(android: android, mac: mac, expires: clock() + Self.handshakeLifetime)
            send(peer, "CHALLENGE \(mac) \(ResumeProof.tag(.server, android, mac, key: key))"); return
        }
        if line.hasPrefix("RESUME ") {
            // Consume even on failure. One proof/nonce pair can be used only once.
            guard let c = challenges.removeValue(forKey: peer), let paired,
                  let key = ResumeProof.bytes(paired.secret[...], count: 16),
                  ResumeProof.verifyClient(line.dropFirst(7), android: c.android, mac: c.mac, key: key) else { trace("resume.proof_invalid_or_expired", peer, nil); send(peer, "DENY"); return }
            trace("resume.proof_verified", peer, nil); challenges.removeAll()
            approve(peer, key: RecordCipher.deriveSessionKey(tokenHex: paired.secret, androidNonceHex: c.android, macNonceHex: c.mac)); return
        }
        if line == "PING" || line == "TEST" {
            if expiredPeer == peer { send(peer, "EXPIRED"); return }
            if active == peer { activeExpires = clock() + Self.idleLease }
        }
        if let owner = active ?? awaitingOK?.peer ?? prompt?.central, owner != peer { trace("session.other_peer_busy", peer, nil); send(peer, "BUSY"); return }
        if line == "PING" { send(peer, active == peer ? "PONG" : "DENY"); return }
        if line == "TEST" {
            guard active == peer else { send(peer, "DENY"); return }
            notifications.showTest(); send(peer, "RECEIVED"); return
        }
        guard let incoming = Self.parsePair(line) else { trace("pair.invalid_or_unknown_record", peer, nil); send(peer, "DENY"); return }
        // Do not silently downgrade a saved pairing to the legacy raw bearer-token reconnect.
        guard paired == nil else { trace("pair.denied_already_paired", peer, nil); send(peer, "DENY"); return }
        if prompt != nil { trace("pair.approval_pending", peer, nil); send(peer, "BUSY"); return }
        prompt = PairPrompt(central: peer, model: incoming.model); candidate = incoming; promptExpires = clock() + 60; trace("pair.approval_requested", peer, nil)
    }
    private func isAuthenticated(_ peer: UUID) -> Bool {
        active == peer || (noisePairing?.state == .approved && noisePeer == peer)
    }

    private func handleSms(_ line: String, from peer: UUID) {
        guard isAuthenticated(peer) else { send(peer, "DENY"); return }
        let payload = line.dropFirst(4)
        guard let data = Data(base64Encoded: String(payload)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = obj["id"] as? String else {
            trace("sms.malformed", peer, nil); send(peer, "REJECT 00000000-0000-0000-0000-000000000000 INVALID"); return
        }
        guard let version = (obj["v"] as? NSNumber)?.intValue, version == 1 else { trace("sms.version", peer, nil); send(peer, "REJECT \(id) VERSION"); return }
        guard UUID(uuidString: id) != nil else { trace("sms.bad_id", peer, nil); send(peer, "REJECT \(id) INVALID"); return }
        guard let sender = obj["sender"] as? String, !sender.isEmpty else { trace("sms.bad_sender", peer, nil); send(peer, "REJECT \(id) INVALID"); return }
        guard let body = obj["body"] as? String, !body.isEmpty else { trace("sms.bad_body", peer, nil); send(peer, "REJECT \(id) INVALID"); return }
        guard body.unicodeScalars.count <= 8000 else { trace("sms.oversize", peer, nil); send(peer, "REJECT \(id) OVERSIZE"); return }
        let now = Int64(Date().timeIntervalSince1970)
        guard let receivedAt = (obj["received_at"] as? NSNumber)?.int64Value, abs(receivedAt - now) <= 31_536_000 else { trace("sms.bad_timestamp", peer, nil); send(peer, "REJECT \(id) INVALID"); return }
        let isOtp = (obj["is_otp"] as? NSNumber)?.boolValue ?? false
        let otpCode = obj["otp_code"] as? String
        let message = SmsMessage(id: id, sender: sender, body: body, receivedAt: receivedAt, deliveredAt: now, isOtp: isOtp, otpCode: otpCode)
        do {
            if try messages.insert(message) { smsSink?.show(message); trace("sms.stored", peer, nil) } else { trace("sms.duplicate", peer, nil) }
            send(peer, "ACK \(id)")
        } catch {
            trace("sms.store_failed", peer, (error as NSError).code)
            send(peer, "REJECT \(id) INVALID")
        }
    }
    private func handleBlockResult(_ line: String, from peer: UUID) {
        guard isAuthenticated(peer) else { send(peer, "DENY"); return }
        let ok = line.hasPrefix("BLOCKED ")
        guard let sender = Self.blockArgument(line, verb: ok ? "BLOCKED" : "BLOCK_FAILED"), !sender.isEmpty else {
            trace("block.invalid", peer, nil); send(peer, "DENY"); return
        }
        blockResult(sender, ok)
    }
    static func parsePair(_ line: String) -> PairRecord? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "PAIR", parts[1].utf8.count == 32,
              parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let bytes = Data(base64Encoded: String(parts[2])), !bytes.isEmpty, bytes.count <= 256,
              bytes.base64EncodedString() == String(parts[2]), let model = String(data: bytes, encoding: .utf8),
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              model.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format && $0 != "\u{2028}" && $0 != "\u{2029}" }) else { return nil }
        return PairRecord(secret: String(parts[1]), model: model)
    }
    static func blockArgument(_ line: String, verb: String) -> String? {
        guard line.hasPrefix(verb + " ") else { return nil }
        let b64 = String(line.dropFirst(verb.count + 1))
        return String(data: Data(base64Encoded: b64) ?? Data(), encoding: .utf8)
    }
    func answer(_ id: UUID, accept: Bool) {
        expire(); guard let prompt, prompt.id == id, let candidate else { return }
        defer { self.prompt = nil; self.candidate = nil; changed() }
        guard accept else { trace("approval.denied", prompt.central, nil); send(prompt.central, "DENY"); return }
        do {
            trace("approval.accepted", prompt.central, nil); try store.save(candidate); paired = candidate; trace("keychain.saved", prompt.central, nil)
            approve(prompt.central, key: RecordCipher.deriveSessionKey(tokenHex: candidate.secret, androidNonceHex: nil, macNonceHex: nil))
        } catch { storageError = true; trace("keychain.save_failed", prompt.central, (error as NSError).code); send(prompt.central, "DENY") }
    }
    func disconnected(_ peer: UUID) {
        challenges[peer] = nil
        if awaitingOK?.peer == peer { awaitingOK = nil }
        if active == peer { active = nil; activeKey = nil }
        if prompt?.central == peer { prompt = nil; candidate = nil }
        if noisePeer == peer { noisePairing?.reset(); noisePeer = nil; noiseState = noisePairing?.state ?? .idle }
        changed()
    }
    func reset() {
        challenges.removeAll(); expiredPeer = nil; awaitingOK = nil; active = nil; activeKey = nil; prompt = nil; candidate = nil
        promptExpires = 0; activeExpires = 0
        noiseInvitation?.cancel(); noisePairing?.close(); noiseInvitation = nil; noisePairing = nil; noisePeer = nil; noiseState = .idle
        changed()
    }
    @discardableResult func revoke() -> Bool {
        trace("prune.started", nil, nil); prunePending = true; paired = nil; storageError = true; reset()
        try? noiseKeychain.revokePeer()
        defer { changed() }
        do {
            try pruneGuard.setPending(true)
            try store.revoke() // idempotent, including when unpaired; no online phone needed
            guard try store.load() == nil else { return false }
            try pruneGuard.setPending(false)
            prunePending = false; storageError = false; trace("prune.complete", nil, nil); return true
        } catch { trace("prune.failed", nil, (error as NSError).code); return false }
    }
}

/// A malformed/oversize record is discarded through its newline, not parsed as a suffix.
struct RecordBuffer {
    // Plaintext records stay ≤16384 bytes; an encrypted SMS record is ≤21887 bytes on the wire, so
    // the reassembly cap is raised to fit the base64-expanded AEAD frame.
    static let limit = 24576
    private var bytes: [UInt8] = []
    var pendingBytes: Int { bytes.count }
    private var dropping = false
    mutating func append(_ chunk: Data, emit: (String?) -> Void) {
        for byte in chunk {
            if byte == 10 {
                emit(dropping ? nil : String(decoding: bytes, as: UTF8.self)); bytes.removeAll(keepingCapacity: true); dropping = false
            } else if !dropping {
                if !(32...126).contains(byte) || bytes.count >= Self.limit { dropping = true; bytes.removeAll(keepingCapacity: true) }
                else { bytes.append(byte) }
            }
        }
    }
}
