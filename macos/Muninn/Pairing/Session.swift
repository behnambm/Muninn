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
    private struct Approval { let peer: UUID; let ticket: UUID; let expires: TimeInterval }
    private var challenges: [UUID: Challenge] = [:]
    private var awaitingOK: Approval?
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
        guard pendingOKID(for: peer) == ticket else { return }; trace("session.verified", peer, nil); awaitingOK = nil; expiredPeer = nil; active = peer; activeExpires = clock() + Self.idleLease; changed()
    }
    private func approve(_ peer: UUID) {
        active = nil; awaitingOK = Approval(peer: peer, ticket: UUID(), expires: clock() + Self.handshakeLifetime); send(peer, "OK")
    }
    func expire() {
        let now = clock(); for (id, c) in challenges where now >= c.expires { trace("resume.challenge_timeout", id, nil) }; challenges = challenges.filter { now < $0.value.expires }
        if let peer = active, now >= activeExpires { expiredPeer = peer; active = nil; trace("session.lease_expired", peer, nil); changed() }
        if let ack = awaitingOK, now >= ack.expires { trace("session.ok_timeout", ack.peer, nil); awaitingOK = nil; changed() }
        if let old = prompt, now >= promptExpires { trace("approval.timeout", old.central, nil); prompt = nil; candidate = nil; send(old.central, "DENY"); changed() }
    }
    private(set) var prompt: PairPrompt?
    private var candidate: PairRecord?
    private(set) var storageError = false
    var send: (UUID, String) -> Void = { _, _ in }
    var changed: () -> Void = {}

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
        if storageError { trace("session.storage_unavailable", peer, nil); send(peer, "DENY"); return }
        if line.hasPrefix("SMS ") { handleSms(line, from: peer); return }
        if line.hasPrefix("PROBE ") {
            let raw = line.dropFirst(6)
            guard ResumeProof.bytes(raw, count: 16) != nil else { trace("resume.invalid_probe", peer, nil); challenges[peer] = nil; send(peer, "DENY"); return }
            guard let paired else { trace("resume.no_pairing", peer, nil); send(peer, "UNPAIRED"); return }
            guard let key = ResumeProof.bytes(paired.secret[...], count: 16) else { send(peer, "DENY"); return }
            guard challenges[peer] != nil || challenges.count < 8 else { trace("resume.challenge_capacity", peer, nil); send(peer, "BUSY"); return }
            // The old authenticated phone remains usable while strangers merely probe.
            if active == peer { active = nil }; if awaitingOK?.peer == peer { awaitingOK = nil }
            let android = String(raw), mac = ResumeProof.nonce()
            challenges[peer] = Challenge(android: android, mac: mac, expires: clock() + Self.handshakeLifetime)
            send(peer, "CHALLENGE \(mac) \(ResumeProof.tag(.server, android, mac, key: key))"); return
        }
        if line.hasPrefix("RESUME ") {
            // Consume even on failure. One proof/nonce pair can be used only once.
            guard let c = challenges.removeValue(forKey: peer), let paired,
                  let key = ResumeProof.bytes(paired.secret[...], count: 16),
                  ResumeProof.verifyClient(line.dropFirst(7), android: c.android, mac: c.mac, key: key) else { trace("resume.proof_invalid_or_expired", peer, nil); send(peer, "DENY"); return }
            trace("resume.proof_verified", peer, nil); challenges.removeAll(); approve(peer); return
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
    private func handleSms(_ line: String, from peer: UUID) {
        guard active == peer else { send(peer, "DENY"); return }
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
    func answer(_ id: UUID, accept: Bool) {
        expire(); guard let prompt, prompt.id == id, let candidate else { return }
        defer { self.prompt = nil; self.candidate = nil; changed() }
        guard accept else { trace("approval.denied", prompt.central, nil); send(prompt.central, "DENY"); return }
        do {
            trace("approval.accepted", prompt.central, nil); try store.save(candidate); paired = candidate; trace("keychain.saved", prompt.central, nil); approve(prompt.central)
        } catch { storageError = true; trace("keychain.save_failed", prompt.central, (error as NSError).code); send(prompt.central, "DENY") }
    }
    func disconnected(_ peer: UUID) {
        challenges[peer] = nil
        if awaitingOK?.peer == peer { awaitingOK = nil }
        if active == peer { active = nil }
        if prompt?.central == peer { prompt = nil; candidate = nil }
        changed()
    }
    func reset() {
        challenges.removeAll(); expiredPeer = nil; awaitingOK = nil; active = nil; prompt = nil; candidate = nil
        promptExpires = 0; activeExpires = 0; changed()
    }
    @discardableResult func revoke() -> Bool {
        trace("prune.started", nil, nil); prunePending = true; paired = nil; storageError = true; reset()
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
    static let limit = 16384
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
