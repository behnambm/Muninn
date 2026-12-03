import Combine
import Foundation

/// Presentation state and user intents for the dashboard. All mutations are driven by the
/// app's main-queue session/radio callbacks and SwiftUI actions.
final class DashboardModel: ObservableObject {
    let session: Session
    let radio: PeripheralServing
    let notifications: NotificationServing
    private let messages: MessageStore
    private let preferences: DashboardPreferences
    private let clipboard: ClipboardClient
    private let runtimeInfo: RuntimeInfoProviding

    /// App-level presentation event; the window coordinator decides how to show the window.
    var requestDashboardPresentation: () -> Void = {}

    @Published var tab: DashboardTab = .home
    @Published var confirmPrune = false
    @Published private(set) var pruneSucceeded = false
    @Published private(set) var history: [SmsMessage] = []
    @Published var searchText = "" { didSet { reloadHistory() } }
    @Published var otpOnly = false { didSet { reloadHistory() } }
    @Published private(set) var historyError: String?
    @Published private(set) var totalCount = 0
    @Published private(set) var otpCount = 0
    @Published private(set) var dailyCounts: [DailyCount] = []
    @Published var theme: ThemeChoice {
        didSet { preferences.saveTheme(theme) }
    }
    @Published var codePatterns: [CodePattern] {
        didSet {
            preferences.saveCodePatterns(codePatterns)
            notifications.setCodePatterns(codePatterns)
        }
    }
    @Published private(set) var blockedSenders: Set<String> = []
    @Published private(set) var blockFeedback = ""
    @Published private(set) var pairingQrText: String?
    @Published var pairingSheet: PairingSheet?
    @Published private(set) var qrExpiry: Date?
    @Published private(set) var copyFeedback = ""

    private var shownPrompt: UUID?

    var isConnected: Bool { session.active != nil || session.noiseActive }

    var pairedPhoneLabel: String {
        if session.storageError { return "Unavailable" }
        if session.noiseActive { return "QR-verified phone" }
        if let model = session.paired?.model { return model }
        return "None"
    }

    var canStartQrPairing: Bool {
        guard !session.storageError, !session.prunePending,
              session.paired == nil, session.prompt == nil else { return false }
        return !session.noiseActive && session.noiseState != .pendingApproval && session.noiseState != .handshake
    }

    init(
        session: Session,
        radio: PeripheralServing,
        notifications: NotificationServing,
        messages: MessageStore,
        preferences: DashboardPreferences,
        clipboard: ClipboardClient,
        runtimeInfo: RuntimeInfoProviding
    ) {
        self.session = session
        self.radio = radio
        self.notifications = notifications
        self.messages = messages
        self.preferences = preferences
        self.clipboard = clipboard
        self.runtimeInfo = runtimeInfo
        self.theme = preferences.loadTheme()
        self.codePatterns = preferences.loadCodePatterns()
        notifications.setCodePatterns(self.codePatterns)

        radio.changed = { [weak self] in self?.objectWillChange.send() }
        notifications.changed = { [weak self] in self?.objectWillChange.send() }
        session.changed = { [weak self] in self?.sessionDidChange() }
        session.blockResult = { [weak self] sender, succeeded in
            guard let self else { return }
            if succeeded {
                self.blockedSenders.insert(sender)
                self.blockFeedback = "Blocked \(sender)"
            } else {
                self.blockFeedback = "Could not block \(sender)"
            }
        }
        reloadHistory()
    }

    private func sessionDidChange() {
        objectWillChange.send()
        reloadHistory()
        switch session.noiseState {
        case .pendingApproval:
            pairingSheet = .approval
            pairingQrText = nil
            qrExpiry = nil
        case .handshake:
            break // QR remains visible until the phone is authenticated.
        case .approved, .denied, .failed, .idle:
            pairingSheet = nil
            pairingQrText = nil
            qrExpiry = nil
        }

        guard let prompt = session.prompt else {
            shownPrompt = nil
            return
        }
        guard shownPrompt != prompt.id else { return }
        shownPrompt = prompt.id
        requestDashboardPresentation()
    }

    func block(_ message: SmsMessage) {
        if session.requestBlock(message.sender) {
            blockFeedback = "Blocking \(message.sender)…"
        } else {
            blockFeedback = "Phone not connected — connect it to block this sender."
        }
    }

    func beginQrPairing() {
        guard let text = session.beginNoisePairing() else {
            pairingQrText = nil
            pairingSheet = nil
            return
        }
        pairingQrText = text
        qrExpiry = Date().addingTimeInterval(PairInvitation.defaultLifetime)
        pairingSheet = .qr
    }

    func cancelQrPairing() {
        // Closing the QR view only cancels before identity verification; an approval prompt stays live.
        if session.noiseState == .handshake || session.noiseState == .idle {
            session.cancelNoisePairing()
        }
        pairingQrText = nil
        qrExpiry = nil
        pairingSheet = nil
    }

    func pairingSheetDismissed() {
        if session.noiseState == .handshake || session.noiseState == .idle {
            session.cancelNoisePairing()
        }
        pairingQrText = nil
        qrExpiry = nil
    }

    func approvePhone() {
        session.approveNoisePairing()
        pairingSheet = nil
    }

    func declinePhone() {
        session.declineNoisePairing()
        pairingSheet = nil
    }

    var connectionText: String {
        if session.prunePending { return "Paused • prune incomplete" }
        if session.storageError { return "Keychain unavailable" }
        if session.active != nil { return "Connected • identity verified" }
        if session.noiseActive { return "Connected • QR verified" }
        if session.noiseState == .pendingApproval { return "Phone verified • approve to connect" }
        if session.paired != nil { return "Paired • waiting for phone" }
        return "Waiting for first pairing"
    }

    var connectionTone: ConnectionTone {
        if session.prunePending || session.storageError { return .error }
        if session.active != nil || session.noiseActive { return .connected }
        if session.paired != nil || session.noiseState == .pendingApproval { return .waiting }
        return .idle
    }

    func reloadHistory() {
        do {
            let all = try messages.fetch(otpOnly: false, query: nil)
            totalCount = all.count
            otpCount = all.filter(\.isOtp).count
            history = try messages.fetch(otpOnly: otpOnly, query: searchText)
            dailyCounts = Self.dailyCounts(from: all)
            historyError = nil
        } catch {
            totalCount = 0
            otpCount = 0
            history = []
            dailyCounts = []
            historyError = "Message history could not be loaded. Check disk access and try again."
        }
    }

    private static func dailyCounts(from messages: [SmsMessage]) -> [DailyCount] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var counts: [Date: Int] = [:]
        for message in messages {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(message.deliveredAt)))
            counts[day, default: 0] += 1
        }
        return (0..<7).reversed().map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
            return DailyCount(day: day, count: counts[day] ?? 0)
        }
    }

    func delete(_ message: SmsMessage) {
        do {
            try messages.delete(id: message.id)
            reloadHistory()
        } catch {
            historyError = "Could not delete this message. Try again."
        }
    }

    func clearAll() {
        do {
            try messages.clearAll()
            reloadHistory()
        } catch {
            historyError = "Could not clear message history. Try again."
        }
    }

    /// Appends a fresh regex entry; the settings card edits it in place, and blank entries are ignored.
    func addCodePattern() {
        codePatterns.append(.newPattern)
    }

    func removeCodePatterns(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where codePatterns.indices.contains(index) {
            codePatterns.remove(at: index)
        }
    }

    func removeCodePattern(id: UUID) {
        codePatterns.removeAll { $0.id == id }
    }

    /// Drops entries that can never match; called when the settings card disappears.
    func removeBlankCodePatterns() {
        let kept = codePatterns.filter { !$0.isBlank }
        guard kept.count != codePatterns.count else { return }
        codePatterns = kept
    }

    func code(for message: SmsMessage) -> String? {
        notifications.code(in: message.body) ?? message.otpCode
    }

    func copyCode(_ message: SmsMessage) {
        guard let code = code(for: message), !code.isEmpty else { return }
        _ = clipboard.write(code)
    }

    func copyText(_ message: SmsMessage) {
        guard !message.body.isEmpty else { return }
        _ = clipboard.write(message.body)
    }

    func prune() {
        pruneSucceeded = radio.pruneConnection()
    }

    func copyLogs() {
        copyFeedback = clipboard.write(radio.logSnapshot()) ? "Logs copied" : "Could not copy logs"
    }

    func copyConnectionStatus() {
        let pairing: String
        if session.storageError { pairing = "unavailable" }
        else if session.noiseActive { pairing = "qr-paired" }
        else if session.noiseState == .pendingApproval { pairing = "qr-pending" }
        else if session.paired != nil { pairing = "paired" }
        else { pairing = "unpaired" }
        let state = session.active != nil || session.noiseActive
            ? "verified"
            : (session.prompt == nil ? "waiting" : "awaiting approval")
        let report = "Muninn Mac \(runtimeInfo.appVersion) | macOS \(runtimeInfo.operatingSystemVersion)\nBluetooth: \(radio.diagnosticState)\nPairing: \(pairing)\nSession: \(state)"
        _ = clipboard.write(report)
    }
}
