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
    private var detector: CodeDetecting = ConfigurableCodeDetector(patterns: [.defaultPattern])
    func requestPermission() { }
    func refresh() { }
    func copyCode(_ entry: NotificationEntry) { }
    func setCodePatterns(_ patterns: [CodePattern]) { detector = ConfigurableCodeDetector(patterns: patterns) }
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
    var patternsValue = [CodePattern(type: .exact, pattern: "OTP42")]
    func loadTheme() -> ThemeChoice { themeValue }
    func saveTheme(_ theme: ThemeChoice) { themeValue = theme }
    func loadCodePatterns() -> [CodePattern] { patternsValue }
    func saveCodePatterns(_ patterns: [CodePattern]) { patternsValue = patterns }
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
        check(model.codePatterns == preferences.patternsValue, "loads patterns through injected preferences")
        check(notifications.code(in: "OTP42 here") == "OTP42", "pushes loaded patterns to notifications")
        check(model.totalCount == 2 && model.otpCount == 1, "loads message statistics")
        check(model.connectionTone == .idle, "publishes semantic connection state without view colors")
        check(model.history.first?.id == "recent" && model.dailyCounts.count == 7, "loads recent history and seven activity buckets")

        model.theme = .light
        check(preferences.themeValue == .light, "persists theme through preferences")
        model.codePatterns[0].pattern = "PIN-42"
        check(preferences.patternsValue.map(\.pattern) == ["PIN-42"], "persists in-place pattern edits through preferences")
        check(notifications.code(in: "Your PIN-42") == "PIN-42", "in-place edits update the injected notification detector")

        // Multiple patterns keep their order; an empty list falls back to the phone-reported code.
        model.codePatterns = [
            CodePattern(type: .exact, pattern: "NEVER"),
            CodePattern(type: .regex, pattern: "code ([0-9]+)")
        ]
        check(notifications.code(in: "your code 9876") == "9876", "multiple patterns reach the detector in order")
        check(model.code(for: recent) == "OTP42", "unmatched body falls back to the phone-reported code")
        model.codePatterns = []
        check(notifications.code(in: "OTP42") == nil, "empty pattern list disables detection")
        check(model.code(for: recent) == "OTP42", "empty pattern list keeps the phone-reported fallback")
        check(preferences.patternsValue.isEmpty, "empty pattern list persists")

        model.codePatterns = [CodePattern(type: .exact, pattern: "OTP42")]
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

        // Add/remove/blank-cleanup round-trip through injected preferences.
        let beforeAdd = model.codePatterns
        model.addCodePattern()
        check(model.codePatterns.count == beforeAdd.count + 1, "add appends a pattern entry")
        check(model.codePatterns.last?.type == .regex && model.codePatterns.last?.pattern.isEmpty == true, "add appends an editable regex entry")
        check(model.codePatterns.last?.id != beforeAdd.last?.id, "each pattern entry has its own identity")
        check(preferences.patternsValue.count == model.codePatterns.count, "add persists immediately")
        model.removeCodePatterns(at: IndexSet(integer: model.codePatterns.count - 1))
        check(model.codePatterns == beforeAdd && preferences.patternsValue == beforeAdd, "remove deletes and persists by offset")
        model.codePatterns = [CodePattern(type: .regex, pattern: ""), CodePattern(type: .exact, pattern: "KEEP")]
        model.removeBlankCodePatterns()
        check(model.codePatterns.map(\.pattern) == ["KEEP"], "blank entries are pruned on demand")
        model.removeCodePattern(id: model.codePatterns[0].id)
        check(model.codePatterns.isEmpty && preferences.patternsValue.isEmpty, "remove by id deletes the matching entry")

        // UserDefaults adapter: built-in default, legacy single-pattern migration, ordered list persistence.
        let suite = "MuninnDashboardModelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let adapter = UserDefaultsDashboardPreferences(defaults: defaults)
        check(adapter.loadCodePatterns().map(\.pattern) == [CodePattern.defaultPattern.pattern], "preferences default to the built-in pattern")
        let legacyData = try JSONSerialization.data(withJSONObject: ["type": "wildcard", "pattern": "code *"])
        defaults.set(legacyData, forKey: "codePattern")
        let migrated = adapter.loadCodePatterns()
        check(migrated.count == 1 && migrated[0].type == .wildcard && migrated[0].pattern == "code *", "migrates the legacy single pattern into the list")
        let reloaded = UserDefaultsDashboardPreferences(defaults: defaults).loadCodePatterns()
        check(reloaded == migrated, "migration writes the new key with a stable identity")
        let savedPatterns = [CodePattern(type: .regex, pattern: "[0-9]{6}"), CodePattern(type: .exact, pattern: "X-1")]
        adapter.saveCodePatterns(savedPatterns)
        check(adapter.loadCodePatterns() == savedPatterns, "new key round-trips multiple patterns with identity")
        defaults.set(try JSONSerialization.data(withJSONObject: ["type": "exact", "pattern": "LEGACY"]), forKey: "codePattern")
        check(adapter.loadCodePatterns() == savedPatterns, "new key wins over a leftover legacy key")
        adapter.saveCodePatterns([])
        check(adapter.loadCodePatterns().isEmpty, "empty pattern list persists instead of falling back")
        defaults.removePersistentDomain(forName: suite)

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
