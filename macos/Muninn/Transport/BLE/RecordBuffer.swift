import Foundation

/// Bounded LF record reassembly. Invalid or oversized bytes are discarded through the delimiter.
struct RecordBuffer {
    // Plaintext records stay ≤16384 bytes; encrypted SMS expands to at most 21887 bytes on wire.
    static let limit = 24576
    private var bytes: [UInt8] = []
    private var dropping = false

    var pendingBytes: Int { bytes.count }

    mutating func append(_ chunk: Data, emit: (String?) -> Void) {
        for byte in chunk {
            if byte == 10 {
                emit(dropping ? nil : String(decoding: bytes, as: UTF8.self))
                bytes.removeAll(keepingCapacity: true)
                dropping = false
            } else if !dropping {
                if !(32...126).contains(byte) || bytes.count >= Self.limit {
                    dropping = true
                    bytes.removeAll(keepingCapacity: true)
                } else {
                    bytes.append(byte)
                }
            }
        }
    }
}
