import Foundation

protocol TestNotificationSink {
    func showTest()
}

/// A received SMS. Content is sensitive and must not be included in logs.
struct SmsMessage: Codable, Identifiable, Equatable {
    let id: String
    let sender: String
    let body: String
    let receivedAt: Int64
    let deliveredAt: Int64
    let isOtp: Bool
    let otpCode: String?
}

protocol SmsSink {
    func show(_ message: SmsMessage)
}

protocol MessageStore {
    func insert(_ message: SmsMessage) throws -> Bool
    func fetch(otpOnly: Bool, query: String?) throws -> [SmsMessage]
    func delete(id: String) throws
    func clearAll() throws
}
