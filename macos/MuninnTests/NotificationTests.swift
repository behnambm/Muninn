import Foundation
import UserNotifications

private final class FakePlatform: NotificationPlatform {
    var categories: Set<UNNotificationCategory> = []
    var requests: [UNNotificationRequest] = []
    func configure(delegate: UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) { self.categories = categories }
    func settings(_ completion: @escaping (UNAuthorizationStatus) -> Void) { completion(.authorized) }
    func authorize(_ completion: @escaping () -> Void) { completion() }
    func post(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) { requests.append(request); completion(nil) }
}
@main
private struct NotificationTests {
    static func main() {
        let detector = ConfigurableCodeDetector(pattern: .defaultPattern), platform = FakePlatform()
        var copies: [String] = [], changes = 0, checks = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
            guard value() else { fatalError(label) }; checks += 1
        }
        // Configurable code detector: one case per CodePatternType.
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .exact, pattern: "AB-123")).code(in: "Your code is AB-123 ok") == "AB-123", "exact match")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .exact, pattern: "AB-123")).code(in: "Your code is ab-123 ok") == nil, "exact is case-sensitive")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .exactInsensitive, pattern: "AB-123")).code(in: "Your code is ab-123 ok") == "ab-123", "exact insensitive returns the literal match")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .wildcard, pattern: "code is *.")).code(in: "Your code is 123456.") == "123456", "wildcard captures between prefix and suffix")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .wildcard, pattern: "* end")).code(in: "123456 end") == "123456", "wildcard leading star")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .wildcard, pattern: "code *")).code(in: "code 123456") == "123456", "wildcard trailing star")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .wildcard, pattern: "no star")).code(in: "no star") == "no star", "wildcard without star falls back to exact")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .regex, pattern: "code is ([0-9]+)")).code(in: "Your code is 123456!") == "123456", "regex capture group 1")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .regex, pattern: "[0-9]{4}")).code(in: "pin 1234 here") == "1234", "regex whole match without a group")
        check(ConfigurableCodeDetector(pattern: CodePattern(type: .regex, pattern: "(")).code(in: "anything") == nil, "invalid regex returns nil")
        // The default pattern reproduces the old six-digit behavior.
        check(detector.code(in: "Use 012345.") == "012345", "preserve leading zero")
        check(detector.code(in: "1234567 1234567890 12345") == nil, "only standalone six-digit runs")
        check(detector.code(in: "۱123456 / 123456۷") == nil, "refuse six ASCII digits within mixed-script decimal runs")
        check(detector.code(in: "1234567 later 064321") == "064321", "skip long run and find valid code")
        check(detector.code(in: "No verification code here.") == nil, "no candidate")
        let service = TestNotifications(platform: platform, detector: detector) { copies.append($0) }
        service.changed = { changes += 1 }
        check(platform.categories.map(\.identifier).sorted() == ["MUNINN_CODE", "MUNINN_MESSAGE"], "register both categories")
        let codeCategory = platform.categories.first { $0.identifier == "MUNINN_CODE" }!
        check(codeCategory.actions.map(\.identifier) == ["MUNINN_COPY_CODE", "MUNINN_COPY_TEXT"], "code category has copy code then copy text")
        check(codeCategory.actions.first { $0.identifier == "MUNINN_COPY_CODE" }?.title == "Copy code" && codeCategory.actions.first { $0.identifier == "MUNINN_COPY_CODE" }?.icon != nil, "named native copy-code action and icon")
        check(codeCategory.actions.first { $0.identifier == "MUNINN_COPY_TEXT" }?.title == "Copy text" && codeCategory.actions.first { $0.identifier == "MUNINN_COPY_TEXT" }?.icon != nil, "named native copy-text action and icon")
        let messageCategory = platform.categories.first { $0.identifier == "MUNINN_MESSAGE" }!
        check(messageCategory.actions.map(\.identifier) == ["MUNINN_COPY_TEXT"], "plain messages keep only copy text")
        check(TestNotifications.presentation.isSuperset(of: [.list, .banner, .sound]), "foreground behavior")
        service.receive("Use \"000042\".")
        let first = service.entries[0], nativeFirst = platform.requests[0]
        check(first.code == "000042" && first.body == nativeFirst.content.body, "same entry and native content")
        check(nativeFirst.content.categoryIdentifier == "MUNINN_CODE" && nativeFirst.content.userInfo["muninn.code"] as? String == "000042", "extension metadata")
        let expanded = NotificationViewController.actions(for: nativeFirst.content)
        check(expanded.count == 2 && expanded[0].title == "Copy \"000042\"" && expanded[0].identifier == TestNotifications.copyActionID && expanded[0].icon != nil, "expanded view quotes this notification's code with a copy icon")
        check(expanded[1].title == "Copy text" && expanded[1].identifier == TestNotifications.copyTextActionID, "expanded view adds copy text")
        service.receive("No code")
        check(NotificationViewController.actions(for: platform.requests[1].content).map(\.identifier) == ["MUNINN_COPY_TEXT"], "expanded view keeps copy text for plain messages")
        check(platform.requests[1].content.categoryIdentifier == "MUNINN_MESSAGE" && platform.requests[1].content.userInfo["muninn.code"] == nil, "plain category")
        for _ in 0..<55 { service.showTest() }
        check(changes == 57 && platform.requests.count == 57 && service.entries.count == 50, "bounded observable history")
        check(service.entries.map { $0.id.uuidString } == Array(platform.requests.suffix(50).reversed()).map(\.identifier), "newest first")
        check(Set(platform.requests.map(\.identifier)).count == 57 && Set(platform.requests.map { $0.content.threadIdentifier }).count == 57, "unique requests and independent threads")
        check(service.entries.allSatisfy { entry in entry.code.map { entry.body.contains("\"" + $0 + "\"") } == true }, "native sample bodies visibly quote their code")
        check(copies.isEmpty, "no automatic copying")
        service.handleAction(UNNotificationDefaultActionIdentifier, body: nativeFirst.content.body, code: nil)
        service.handleAction(UNNotificationDismissActionIdentifier, body: nativeFirst.content.body, code: nil)
        service.handleAction(TestNotifications.copyActionID, body: "12345678", code: nil)
        check(copies.isEmpty, "default, dismiss and undetectable code never copy")
        service.handleAction(TestNotifications.copyActionID, body: nativeFirst.content.body, code: nil)
        check(copies == ["000042"], "tapped entry re-detects its digits after eviction, not the latest code")
        service.handleAction(TestNotifications.copyActionID, body: "unrelated body", code: "999999")
        check(copies == ["000042", "999999"], "copy code prefers the stored code over re-detection")
        service.handleAction(TestNotifications.copyTextActionID, body: "Full message body", code: nil)
        check(copies == ["000042", "999999", "Full message body"], "copy text writes the whole body")
        service.copyCode(first)
        check(copies == ["000042", "999999", "Full message body", "000042"], "dashboard copy also explicit")
        service.setCodePattern(CodePattern(type: .exact, pattern: "TOTP42"))
        check(service.code(in: "Your code is TOTP42 today") == "TOTP42", "setCodePattern reconfigures detection")
        print("PASS: \(checks) notification checks (no live notifications, installation or system clipboard)")
    }
}
