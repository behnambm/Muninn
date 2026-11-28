import Foundation

/// CoreBluetooth send credits apply to the whole manager. Keep order across chunks and peers.
struct NotificationFIFO {
    struct Chunk { let peer: UUID; let data: Data; let ticket: UUID?; let final: Bool }
    static let limit = 128
    static let maxChunksPerReply = 6   // longest v1 line: CHALLENGE + 32 + 64 + LF
    private var queue: [Chunk] = []
    var count: Int { queue.count }
    func canReply(toLines count: Int) -> Bool { count <= (Self.limit - queue.count) / Self.maxChunksPerReply }
    mutating func enqueue(peer: UUID, record: String, ticket: UUID?, mtu: Int) -> Bool {
        let bytes = Data((record + "\n").utf8), size = min(20, mtu)
        guard size > 0, bytes.count <= 120 else { return false }
        let needed = (bytes.count + size - 1) / size
        guard needed <= Self.limit - queue.count else { return false }
        for start in stride(from: 0, to: bytes.count, by: size) {
            let end = min(bytes.count, start + size)
            queue.append(Chunk(peer: peer, data: bytes[start..<end], ticket: ticket, final: end == bytes.count))
        }
        return true
    }
    mutating func clear(_ peer: UUID) { queue.removeAll { $0.peer == peer } }
    mutating func drain(isCurrent: (Chunk) -> Bool, send: (Chunk) -> Bool, completed: (UUID, UUID) -> Void) {
        while let chunk = queue.first {
            guard isCurrent(chunk) else { queue.removeFirst(); continue }
            guard send(chunk) else { return } // same bytes retried on next credit
            queue.removeFirst()
            if chunk.final, let ticket = chunk.ticket { completed(chunk.peer, ticket) }
        }
    }
}

/// Invalidate queued timers across manual restart, sleep/wake or manager replacement.
struct RadioGeneration {
    private(set) var id = UUID()
    private(set) var asleep = false
    mutating func invalidate() { id = UUID() }
    mutating func sleep() { asleep = true; invalidate() }
    mutating func wake() { asleep = false; invalidate() }
    func accepts(_ captured: UUID) -> Bool { !asleep && id == captured }
}

struct RecoveryBackoff {
    private var failures = 0
    mutating func next() -> TimeInterval { defer { failures = min(failures + 1, 5) }; return min(30, pow(2.0, Double(failures))) }
    mutating func clear() { failures = 0 }
}

/// A new subscription gets a new local session ID even when CoreBluetooth reuses the central UUID.
struct SubscriptionTable<Central: AnyObject> {
    struct Link { let id: UUID; let central: Central }
    private(set) var byRadio: [UUID: Link] = [:]
    mutating func replace(_ radio: UUID, _ central: Central) -> (retired: UUID?, fresh: UUID)? {
        guard byRadio[radio] != nil || byRadio.count < 8 else { return nil }
        let old = byRadio[radio]?.id, fresh = UUID(); byRadio[radio] = Link(id: fresh, central: central); return (old, fresh)
    }
    mutating func remove(_ radio: UUID, matching id: UUID) -> UUID? {
        guard byRadio[radio]?.id == id else { return nil }; return byRadio.removeValue(forKey: radio)?.id
    }
    func link(id: UUID) -> Link? { byRadio.values.first { $0.id == id } }
}
