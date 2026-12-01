import Foundation
import CryptoKit

private final class PairingStore: PairStore {
    var record: PairRecord?
    func load() throws -> PairRecord? { record }
    func save(_ record: PairRecord) throws { self.record = record }
    func revoke() throws { record = nil }
}
private final class TestSink: TestNotificationSink { var testCalls = 0; func showTest() { testCalls += 1 } }
private final class SmsRecorder: SmsSink { var shown: [SmsMessage] = []; func show(_ m: SmsMessage) { shown.append(m) } }

@main struct SmsTests {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
            if !condition() { fatalError("line \(line): \(message)") }; checks += 1
        }
        func smsLine(id: String = UUID().uuidString, sender: String = "Bank", body: String = "Code 123456",
                     v: Int = 1, receivedAt: Int64 = Int64(Date().timeIntervalSince1970),
                     isOtp: Bool = true, otpCode: String? = "123456") -> String {
            var obj: [String: Any] = ["v": v, "id": id, "sender": sender, "body": body, "received_at": receivedAt, "is_otp": isOtp]
            obj["otp_code"] = otpCode ?? NSNull()
            let data = try! JSONSerialization.data(withJSONObject: obj)
            return "SMS " + data.base64EncodedString()
        }
        func activate(_ s: Session, _ peer: UUID) -> SymmetricKey {
            let secret = String(repeating: "ab", count: 16)
            let record = "PAIR " + secret + " " + Data("Pixel 8".utf8).base64EncodedString()
            s.handle(record, from: peer); s.answer(s.prompt!.id, accept: true)
            let ticket = s.pendingOKID(for: peer)!; s.sentOK(to: peer, ticket: ticket)
            return RecordCipher.deriveSessionKey(tokenHex: secret, androidNonceHex: nil, macNonceHex: nil)
        }
        func encryptedSms(_ record: String, key: SymmetricKey) -> String {
            RecordCipher.encrypt(record, key: key, aad: RecordCipher.aadAndroidToMac)
        }

        // Session SMS routing: authenticate, then exercise ACK / REJECT / dedup / notifications.
        let pairingStore = PairingStore(), sink = TestSink(), messages = InMemoryMessageStore(), recorder = SmsRecorder()
        let s = Session(store: pairingStore, notifications: sink, messages: messages, smsSink: recorder)
        var replies: [(UUID, String)] = []; s.send = { replies.append(($0, $1)) }
        func lastReply() -> String { replies.last!.1 }
        let a = UUID(), b = UUID()

        s.handle(smsLine(), from: a)
        check(lastReply() == "DENY" && recorder.shown.isEmpty, "unauthenticated SMS denied")
        let sessionKey = activate(s, a)
        check(s.active == a, "activated")

        let id1 = UUID().uuidString
        s.handle(encryptedSms(smsLine(id: id1, sender: "Bank", body: "Your code is 123456", isOtp: true, otpCode: "123456"), key: sessionKey), from: a)
        check(lastReply() == "ACK \(id1)" && recorder.shown.count == 1 && (try! messages.fetch(otpOnly: false, query: nil)).count == 1, "valid SMS acked, stored and shown")

        s.handle(encryptedSms(smsLine(id: id1, sender: "Bank", body: "Your code is 123456", isOtp: true, otpCode: "123456"), key: sessionKey), from: a)
        check(lastReply() == "ACK \(id1)" && recorder.shown.count == 1, "duplicate acked without a second notification")

        s.handle(smsLine(), from: b)
        check(lastReply() == "DENY", "another peer cannot send SMS")

        s.handle(encryptedSms(smsLine(id: UUID().uuidString, v: 2), key: sessionKey), from: a)
        check(lastReply().hasPrefix("REJECT ") && lastReply().hasSuffix(" VERSION"), "version mismatch rejected")

        s.handle(encryptedSms(smsLine(id: UUID().uuidString, body: String(repeating: "x", count: 8001)), key: sessionKey), from: a)
        check(lastReply().hasSuffix(" OVERSIZE"), "body over 8000 code points rejected")

        s.handle(encryptedSms(smsLine(id: "not-a-uuid"), key: sessionKey), from: a)
        check(lastReply().hasSuffix(" INVALID"), "invalid id rejected")

        s.handle(encryptedSms(smsLine(id: UUID().uuidString, body: ""), key: sessionKey), from: a)
        check(lastReply().hasSuffix(" INVALID"), "empty body rejected")

        s.handle(encryptedSms(smsLine(id: UUID().uuidString, receivedAt: Int64(Date().timeIntervalSince1970) - 32_000_000), key: sessionKey), from: a)
        check(lastReply().hasSuffix(" INVALID"), "stale timestamp rejected")

        let id2 = UUID().uuidString
        s.handle(encryptedSms(smsLine(id: id2, sender: "Alice", body: "Hello", isOtp: false, otpCode: nil), key: sessionKey), from: a)
        check(lastReply() == "ACK \(id2)" && recorder.shown.last?.otpCode == nil && recorder.shown.last?.isOtp == false, "plain SMS acked with no code")

        // RecordBuffer limit raised to 24576 bytes/record to fit base64-expanded encrypted frames.
        var buffer = RecordBuffer(); var emitted: [String?] = []
        buffer.append(Data((String(repeating: "A", count: 24577) + "\nNEXT\n").utf8)) { emitted.append($0) }
        check(emitted == [nil, "NEXT"], "record over 24576 bytes discarded and parser recovers")
        buffer.append(Data((String(repeating: "B", count: 24576) + "\n").utf8)) { emitted.append($0) }
        check(emitted.last == String(repeating: "B", count: 24576), "record at 24576 bytes accepted")

        // In-memory store search and OTP filter.
        check((try! messages.fetch(otpOnly: true, query: nil)).count == 1, "in-memory otp filter")
        check((try! messages.fetch(otpOnly: false, query: "alice")).map(\.id) == [id2], "in-memory sender search")
        check((try! messages.fetch(otpOnly: false, query: "code")).count == 1, "in-memory body search")
        check((try! messages.fetch(otpOnly: false, query: "zzz")).isEmpty, "in-memory no match")

        // SQLite store: dedup, fetch, search, otp filter, delete, clear.
        let path = NSTemporaryDirectory() + "muninn-sms-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let sqlite = try! SQLiteMessageStore(path: path)
        let sm = SmsMessage(id: UUID().uuidString, sender: "Bank", body: "OTP 654321", receivedAt: 1, deliveredAt: 2, isOtp: true, otpCode: "654321")
        check((try! sqlite.insert(sm)) == true, "sqlite first insert")
        check((try! sqlite.insert(sm)) == false, "sqlite duplicate insert returns false")
        let plain = SmsMessage(id: UUID().uuidString, sender: "Alice", body: "hi", receivedAt: 1, deliveredAt: 3, isOtp: false, otpCode: nil)
        _ = try! sqlite.insert(plain)
        check((try! sqlite.fetch(otpOnly: false, query: nil)).count == 2, "sqlite fetch all")
        check((try! sqlite.fetch(otpOnly: true, query: nil)).map(\.id) == [sm.id], "sqlite otp filter")
        check((try! sqlite.fetch(otpOnly: false, query: "alice")).map(\.id) == [plain.id], "sqlite sender search case-insensitive")
        check((try! sqlite.fetch(otpOnly: false, query: "otp")).map(\.id) == [sm.id], "sqlite body search case-insensitive")
        check((try! sqlite.fetch(otpOnly: false, query: "zzz")).isEmpty, "sqlite no match")
        check((try! sqlite.fetch(otpOnly: false, query: nil)).first?.id == plain.id, "sqlite newest first")
        try! sqlite.delete(id: sm.id)
        check((try! sqlite.fetch(otpOnly: false, query: nil)).count == 1, "sqlite delete")
        try! sqlite.clearAll()
        check((try! sqlite.fetch(otpOnly: false, query: nil)).isEmpty, "sqlite clear all")

        print("PASS: \(checks) SMS envelope, dedup, history and record-limit checks")
    }
}
