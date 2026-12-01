import Foundation

/// Deterministic in-memory implementation for tests and protocol interop harnesses only.
final class InMemoryMessageStore: MessageStore {
    private var rows: [String: SmsMessage] = [:]

    func insert(_ message: SmsMessage) throws -> Bool {
        guard rows[message.id] == nil else { return false }
        rows[message.id] = message
        return true
    }

    func fetch(otpOnly: Bool, query: String?) throws -> [SmsMessage] {
        let normalizedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rows.values
            .sorted { $0.deliveredAt > $1.deliveredAt }
            .filter { message in
                if otpOnly && !message.isOtp { return false }
                guard let normalizedQuery, !normalizedQuery.isEmpty else { return true }
                return message.sender.lowercased().contains(normalizedQuery)
                    || message.body.lowercased().contains(normalizedQuery)
            }
    }

    func delete(id: String) throws {
        rows.removeValue(forKey: id)
    }

    func clearAll() throws {
        rows.removeAll()
    }
}
