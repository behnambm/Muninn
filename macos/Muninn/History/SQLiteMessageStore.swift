import Foundation
import SQLite3

/// Main-thread SQLite history. Message content (sender/body/otp_code) is never logged.
/// Encrypt-at-rest is a TODO for the real-SMS milestone.
final class SQLiteMessageStore: MessageStore {
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        var handle: OpaquePointer?
        let rc = sqlite3_open(path, &handle)
        guard rc == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw NSError(domain: "SQLiteMessageStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "Could not open message database"])
        }
        db = handle
        try exec("""
        CREATE TABLE IF NOT EXISTS messages(
            id TEXT PRIMARY KEY,
            sender TEXT NOT NULL,
            body TEXT NOT NULL,
            received_at INTEGER NOT NULL,
            delivered_at INTEGER NOT NULL,
            is_otp INTEGER NOT NULL,
            otp_code TEXT
        );
        """)
    }

    deinit { if let db { sqlite3_close(db) } }

    func insert(_ m: SmsMessage) throws -> Bool {
        let sql = "INSERT OR IGNORE INTO messages(id, sender, body, received_at, delivered_at, is_otp, otp_code) VALUES (?,?,?,?,?,?,?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let handle = stmt else { throw lastError() }
        defer { sqlite3_finalize(handle) }
        sqlite3_bind_text(handle, 1, m.id, -1, Self.transient)
        sqlite3_bind_text(handle, 2, m.sender, -1, Self.transient)
        sqlite3_bind_text(handle, 3, m.body, -1, Self.transient)
        sqlite3_bind_int64(handle, 4, m.receivedAt)
        sqlite3_bind_int64(handle, 5, m.deliveredAt)
        sqlite3_bind_int(handle, 6, m.isOtp ? 1 : 0)
        if let code = m.otpCode { sqlite3_bind_text(handle, 7, code, -1, Self.transient) }
        else { sqlite3_bind_null(handle, 7) }
        guard sqlite3_step(handle) == SQLITE_DONE else { throw lastError() }
        return sqlite3_changes(db) > 0
    }

    func fetch(otpOnly: Bool, query: String?) throws -> [SmsMessage] {
        var sql = "SELECT id, sender, body, received_at, delivered_at, is_otp, otp_code FROM messages"
        var clauses: [String] = []
        if otpOnly { clauses.append("is_otp = 1") }
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q, !q.isEmpty { clauses.append("(lower(sender) LIKE lower(?) OR lower(body) LIKE lower(?))") }
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        sql += " ORDER BY delivered_at DESC, rowid DESC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let handle = stmt else { throw lastError() }
        defer { sqlite3_finalize(handle) }
        if let q, !q.isEmpty {
            let like = "%\(q)%"
            sqlite3_bind_text(handle, 1, like, -1, Self.transient)
            sqlite3_bind_text(handle, 2, like, -1, Self.transient)
        }
        var result: [SmsMessage] = []
        while sqlite3_step(handle) == SQLITE_ROW {
            let id = Self.columnText(handle, 0)
            let sender = Self.columnText(handle, 1)
            let body = Self.columnText(handle, 2)
            let receivedAt = sqlite3_column_int64(handle, 3)
            let deliveredAt = sqlite3_column_int64(handle, 4)
            let isOtp = sqlite3_column_int(handle, 5) != 0
            let otpCode = Self.nullableColumnText(handle, 6)
            result.append(SmsMessage(id: id, sender: sender, body: body, receivedAt: receivedAt, deliveredAt: deliveredAt, isOtp: isOtp, otpCode: otpCode))
        }
        return result
    }

    func delete(id: String) throws {
        var stmt: OpaquePointer?
        let sql = "DELETE FROM messages WHERE id = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let handle = stmt else { throw lastError() }
        defer { sqlite3_finalize(handle) }
        sqlite3_bind_text(handle, 1, id, -1, Self.transient)
        guard sqlite3_step(handle) == SQLITE_DONE else { throw lastError() }
    }

    func clearAll() throws { try exec("DELETE FROM messages;") }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        guard rc == SQLITE_OK else {
            let message = err.map { String(cString: $0) } ?? "sqlite error \(rc)"
            sqlite3_free(err)
            throw NSError(domain: "SQLiteMessageStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: c)
    }

    private static func nullableColumnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: c)
    }

    private func lastError() -> NSError {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
        return NSError(domain: "SQLiteMessageStore", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
