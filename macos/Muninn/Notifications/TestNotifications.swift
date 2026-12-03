import AppKit
import Foundation
import UserNotifications

struct NotificationEntry: Identifiable {
    let id: UUID
    let body: String
    let code: String?
    let date: Date
}

protocol CodeDetecting {
    func codeRange(in body: String) -> Range<String.Index>?
}
extension CodeDetecting {
    func code(in body: String) -> String? { codeRange(in: body).map { String(body[$0]) } }
}

protocol NotificationServing: AnyObject, TestNotificationSink {
    var status: String { get }
    var entries: [NotificationEntry] { get }
    var changed: () -> Void { get set }
    func requestPermission()
    func refresh()
    func copyCode(_ entry: NotificationEntry)
    func setCodePatterns(_ patterns: [CodePattern])
    func code(in body: String) -> String?
}

/// Small platform boundary; tests exercise the service without a bundle, user prompts or banners.
protocol NotificationPlatform {
    func configure(delegate: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>)
    func settings(_ completion: @escaping (UNAuthorizationStatus) -> Void)
    func authorize(_ completion: @escaping () -> Void)
    func post(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void)
}
private struct SystemNotifications: NotificationPlatform {
    let center = UNUserNotificationCenter.current()
    func configure(delegate: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) {
        center.delegate = delegate
        center.setNotificationCategories(categories)
    }
    func settings(_ completion: @escaping (UNAuthorizationStatus) -> Void) {
        center.getNotificationSettings { completion($0.authorizationStatus) }
    }
    func authorize(_ completion: @escaping () -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in completion() }
    }
    func post(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) {
        center.add(request, withCompletionHandler: completion)
    }
}

final class TestNotifications: NSObject, NotificationServing, SmsSink, UNUserNotificationCenterDelegate {
    static let messageID = "MUNINN_MESSAGE"
    static let codeID = "MUNINN_CODE"
    static let copyActionID = "MUNINN_COPY_CODE"
    static let copyTextActionID = "MUNINN_COPY_TEXT"
    static let presentation: UNNotificationPresentationOptions = [.list, .banner, .sound]
    private let platform: NotificationPlatform
    private var detector: CodeDetecting
    private let writeClipboard: (String) -> Void
    var changed: () -> Void = {}
    private(set) var entries: [NotificationEntry] = []
    private(set) var status = "Checking authorization…" { didSet { changed() } }

    override convenience init() {
        self.init(platform: SystemNotifications(), detector: ConfigurableCodeDetector(patterns: [.defaultPattern])) { code in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(code, forType: .string)
        }
    }
    init(platform: NotificationPlatform, detector: CodeDetecting, writeClipboard: @escaping (String) -> Void) {
        self.platform = platform; self.detector = detector; self.writeClipboard = writeClipboard
        super.init()
        let copyCode = UNNotificationAction(identifier: Self.copyActionID, title: "Copy code",
            options: [.authenticationRequired], icon: .init(systemImageName: "doc.on.doc"))
        let copyText = UNNotificationAction(identifier: Self.copyTextActionID, title: "Copy text",
            options: [.authenticationRequired], icon: .init(systemImageName: "doc.on.doc"))
        let code = UNNotificationCategory(identifier: Self.codeID, actions: [copyCode, copyText], intentIdentifiers: [])
        let message = UNNotificationCategory(identifier: Self.messageID, actions: [copyText], intentIdentifiers: [])
        platform.configure(delegate: self, categories: [message, code])
    }
    func refresh() {
        platform.settings { [weak self] authorization in
            let text: String
            switch authorization {
            case .authorized, .provisional: text = "Allowed"
            case .denied: text = "Denied • enable in System Settings → Notifications → Muninn"
            case .notDetermined: text = "Not requested"
            @unknown default: text = "Unavailable"
            }
            DispatchQueue.main.async { self?.status = text }
        }
    }
    func requestPermission() { platform.authorize { [weak self] in self?.refresh() } }
    func setCodePatterns(_ patterns: [CodePattern]) { detector = ConfigurableCodeDetector(patterns: patterns) }
    func code(in body: String) -> String? { detector.code(in: body) }
    func showTest() {
        let sample = String(format: "%06d", Int.random(in: 0...999999))
        receive("Test message from your paired Android phone. Your code is \(sample).")
    }
    // A real SMS, already persisted by the session. Title = sender, body = body. The configurable
    // detector locates the code (falling back to the phone-reported OTP), which drives the category
    // and the expanded copy action via userInfo.
    func show(_ message: SmsMessage) {
        let code = detector.code(in: message.body) ?? message.otpCode
        let content = UNMutableNotificationContent()
        content.title = message.sender
        content.body = message.body
        content.sound = .default
        // macOS and the user's notification settings own banner duration; time-sensitive asks for
        // the longer on-screen/persistent treatment where the user allows it.
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = message.id
        if let code {
            content.categoryIdentifier = Self.codeID
            content.userInfo["muninn.code"] = code
        } else {
            content.categoryIdentifier = Self.messageID
        }
        let request = UNNotificationRequest(identifier: message.id, content: content, trigger: nil)
        platform.post(request) { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.status = "Notification unavailable. Check notification permissions." } }
        }
    }
    // The session and UI call this service on the main queue. Never touch the pasteboard on receipt.
    func receive(_ body: String) {
        let range = detector.codeRange(in: body)
        let code = range.map { String(body[$0]) }
        var displayed = body
        if let code, let range {
            let left = body[..<range.lowerBound].last, right = body[range.upperBound...].first
            if !(left == "\"" && right == "\"") && !(left == "“" && right == "”") {
                displayed.replaceSubrange(range, with: "\"\(code)\"")
            }
        }
        let entry = NotificationEntry(id: UUID(), body: displayed, code: code, date: Date())
        entries.insert(entry, at: 0)
        if entries.count > 50 { entries.removeLast() }
        changed()
        let content = UNMutableNotificationContent()
        content.title = "Muninn"; content.body = entry.body; content.sound = .default
        // macOS and the user's notification settings own banner duration; time-sensitive asks for
        // the longer on-screen/persistent treatment where the user allows it.
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = entry.id.uuidString
        if let code = entry.code {
            content.categoryIdentifier = Self.codeID
            content.userInfo["muninn.code"] = code
        } else { content.categoryIdentifier = Self.messageID }
        let request = UNNotificationRequest(identifier: entry.id.uuidString, content: content, trigger: nil)
        platform.post(request) { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.status = "Test notification unavailable. Check notification permissions." } }
        }
    }
    func copyCode(_ entry: NotificationEntry) {
        if let code = detector.code(in: entry.body) { writeClipboard(code) }
    }
    func handleAction(_ action: String, body: String, code: String?) {
        if action == Self.copyActionID {
            if let code = code ?? detector.code(in: body) { writeClipboard(code) }
        } else if action == Self.copyTextActionID {
            writeClipboard(body)
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let content = response.notification.request.content
        let code = content.userInfo["muninn.code"] as? String
        DispatchQueue.main.async {
            self.handleAction(action, body: content.body, code: code)
            completionHandler()
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.presentation)
    }
}
