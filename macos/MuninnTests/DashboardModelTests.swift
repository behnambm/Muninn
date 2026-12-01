import Foundation
import UserNotifications

private final class MemoryPairStore: PairStore {
    var record: PairRecord?
    func load() throws -> PairRecord? { record }
    func save(_ record: PairRecord) throws { self.record = record }
    func revoke() throws { record = nil }
}

private final class DashboardTestNotifications: NotificationServing {
    var status = "Allowed"
    var entries: [NotificationEntry] = []
    var changed: () -> Void = {}
    private var detector: CodeDetecting = ConfigurableCodeDetector(pattern: .defaultPattern)
    func requestPermission() { }
    func refresh() { }
    func copyCode(_ entry: NotificationEntry) { }
    func setCodePattern(_ pattern: CodePattern) { detector = ConfigurableCodeDetector(pattern: pattern) }
    func code(in body: String) -> String? { detector.code(in: body) }
    func showTest() { }
    func show(_ message: SmsMessage) { }
}

private final class DashboardTestRadio: PeripheralServing {
    var status = "Ready"
    var diagnosticState = "powered on / advertising"
    var changed: () -> Void = {}
    var snapshot = "safe log snapshot"
    var shouldPrune = true
    func logSnapshot() -> String { snapshot }
    func start() { }
    func resetPeers() { }
    func pruneConnection() -> Bool { shouldPrune }
}

private final class MemoryPreferences: DashboardPreferences {
    var themeValue = ThemeChoice.dark
    var patternValue = CodePattern(type: .exact, pattern: "OTP42")
    func loadTheme() -> ThemeChoice { themeValue }
    func saveTheme(_ theme: ThemeChoice) { themeValue = theme }
    func loadCodePattern() -> CodePattern { patternValue }
    func saveCodePattern(_ pattern: CodePattern) { patternValue = pattern }
}

private final class MemoryClipboard: ClipboardClient {
    var values: [String] = []
    var succeeds = true
    func write(_ value: String) -> Bool {
        values.append(value)
        return succeeds
    }
}

private struct FixedRuntimeInfo: RuntimeInfoProviding {
    var appVersion = "1.2.3"
    var operatingSystemVersion = "14.5.0"
}

@main
private struct DashboardModelTests {
    static func main() throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            guard value() else { fatalError(message) }
            checks += 1
        }

        let store = InMemoryMessageStore()
        let recent = SmsMessage(id: "recent", sender: "Alice", body: "OTP42 is your code", receivedAt: 10, deliveredAt: 20, isOtp: true, otpCode: "OTP42")
        let older = SmsMessage(id: "older", sender: "Bank", body: "Transfer complete", receivedAt: 5, deliveredAt: 10, isOtp: false, otpCode: nil)
        _ = try store.insert(recent)
        _ = try store.insert(older)

        let notifications = DashboardTestNotifications()
        let radio = DashboardTestRadio()
        let preferences = MemoryPreferences()
        let clipboard = MemoryClipboard()
        let session = Session(store: MemoryPairStore(), notifications: notifications, messages: store)
        let model = DashboardModel(
            session: session,
            radio: radio,
            notifications: notifications,
            messages: store,
            preferences: preferences,
            clipboard: clipboard,
            runtimeInfo: FixedRuntimeInfo()
        )

        check(model.theme == .dark, "loads theme through injected preferences")
        check(model.codePattern == preferences.patternValue, "loads pattern through injected preferences")
        check(model.totalCount == 2 && model.otpCount == 1, "loads message statistics")
        check(model.connectionTone == .idle, "publishes semantic connection state without view colors")
        check(model.history.first?.id == "recent" && model.dailyCounts.count == 7, "loads recent history and seven activity buckets")

        model.theme = .light
        check(preferences.themeValue == .light, "persists theme through preferences")
        model.codePattern = CodePattern(type: .exact, pattern: "PIN-42")
        check(preferences.patternValue.pattern == "PIN-42", "persists code pattern through preferences")
        check(notifications.code(in: "Your PIN-42") == "PIN-42", "updates injected notification detector")

        model.searchText = "alice"
        check(model.history.map(\.id) == ["recent"], "search reloads history")
        model.searchText = ""
        model.otpOnly = true
        check(model.history.map(\.id) == ["recent"], "OTP filter reloads history")
        model.otpOnly = false

        model.copyCode(recent)
        model.copyText(recent)
        check(clipboard.values.suffix(2).elementsEqual(["OTP42", recent.body]), "copy actions use injected clipboard")
        model.copyLogs()
        check(model.copyFeedback == "Logs copied" && clipboard.values.last == radio.snapshot, "diagnostics use injected clipboard")
        model.copyConnectionStatus()
        check(clipboard.values.last?.contains("Muninn Mac 1.2.3 | macOS 14.5.0") == true, "status uses injected runtime information")
        check(clipboard.values.last?.contains(recent.body) == false, "status excludes message content")

        model.delete(older)
        check(model.totalCount == 1 && model.historyError == nil, "delete refreshes history after success")
        model.prune()
        check(model.pruneSucceeded, "prune delegates to the radio boundary")

        var presentations = 0
        model.requestDashboardPresentation = { presentations += 1 }
        let peer = UUID()
        let token = String(repeating: "ab", count: 16)
        let device = Data("Test phone".utf8).base64EncodedString()
        session.handle("PAIR \(token) \(device)", from: peer)
        check(session.prompt?.central == peer && presentations == 1, "pairing request emits one presentation event")

        print("PASS: \(checks) dashboard state, dependency-injection, and user-action checks")
    }
}
