import Foundation

// Each process owns a virtual Mac. Only the radio, OS storage, user and notification sink are simulated.
final class MemoryStore: PairStore {
    var record: PairRecord?
    func load() throws -> PairRecord? { record }
    func save(_ record: PairRecord) throws { self.record = record }
    func revoke() throws { record = nil }
}
final class Notifications: TestNotificationSink {
    var count = 0
    func showTest() { count += 1 }
}
final class SmsSinkCapture: SmsSink {
    var received: [SmsMessage] = []
    func show(_ message: SmsMessage) { received.append(message) }
}
func output(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
let store = MemoryStore(), sink = Notifications()
let messageStore = InMemoryMessageStore(), smsSink = SmsSinkCapture()
var peer = UUID(), dropResponse = false, approvals = 0
func makeSession() -> Session { Session(store: store, notifications: sink, messages: messageStore, smsSink: smsSink) }
var session = makeSession()
func wire() {
    session.send = { id, reply in
        precondition(id == peer)
        if dropResponse { output("LOST"); dropResponse = false; return }
        let wire = session.encryptOutgoing(reply, to: id) ?? reply
        let bytes = Array((wire + "\n").utf8)
        // Stress framing with fragments smaller than a typical negotiated ATT payload.
        for start in stride(from: 0, to: bytes.count, by: 13) {
            output(Data(bytes[start..<min(start + 13, bytes.count)]).base64EncodedString())
        }
        if reply == "OK", let ticket = session.pendingOKID(for: id) { session.sentOK(to: id, ticket: ticket) }
    }
}
wire()
var framer = RecordBuffer()
while let line = readLine() {
    switch line {
    case "AIR:PRUNE":
        peer = UUID(); framer = RecordBuffer(); dropResponse = false
        precondition(session.revoke() && store.record == nil); output("READY")
    case "AIR:RESTART":
        session.disconnected(peer); peer = UUID(); framer = RecordBuffer()
        session = makeSession(); wire(); output("READY")
    case "AIR:NEW_ADDRESS":
        // No unsubscribe callback for the previous link; a fresh central reaches a live peripheral.
        peer = UUID(); framer = RecordBuffer(); output("READY")
    case "AIR:HINT":
        guard let value = session.discoveryHint() else { exit(3) }
        output(value.base64EncodedString())
    case "AIR:MOVE":
        session.disconnected(peer); peer = UUID(); framer = RecordBuffer(); output("READY")
    case "AIR:LOSE_REPLY": dropResponse = true; output("READY")
    case "AIR:COUNTS": output("\(approvals) \(sink.count)")
    case "AIR:SMS_COUNT": output("\(smsSink.received.count) \(try! messageStore.fetch(otpOnly: false, query: nil).count)")
    default:
        guard let bytes = Data(base64Encoded: line), (1...20).contains(bytes.count) else { exit(1) }
        output("WRITE_OK")
        framer.append(bytes) { record in
            guard let record else { exit(2) }
            session.handle(record, from: peer)
            if let pending = session.prompt {
                precondition(pending.model == "Muninn آزمون"); approvals += 1
                session.answer(pending.id, accept: true)
            }
        }
    }
}
