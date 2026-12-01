import AppKit
import Charts
import SwiftUI

enum ThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self { case .system: return "System"; case .light: return "Light"; case .dark: return "Dark" }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: return nil; case .light: return .light; case .dark: return .dark }
    }
}

enum Tab: String, CaseIterable, Identifiable {
    case home, messages, settings
    var id: String { rawValue }
    var label: String {
        switch self { case .home: return "Home"; case .messages: return "Messages"; case .settings: return "Settings" }
    }
    var systemImage: String {
        switch self { case .home: return "house.fill"; case .messages: return "message.fill"; case .settings: return "gearshape.fill" }
    }
}

/// One calendar day's message count, for the activity chart.
struct DailyCount: Identifiable {
    let day: Date
    let count: Int
    var id: Date { day }
}

/// The single modal the Dashboard presents during QR pairing: first the QR code, then the
/// approve/decline request once the phone has verified.
enum PairingSheet: Identifiable {
    case qr, approval
    var id: Int { switch self { case .qr: return 0; case .approval: return 1 } }
}

final class DashboardModel: ObservableObject {
    let session: Session
    let radio: PeripheralServing
    let notifications: NotificationServing
    let messages: MessageStore
    var present: () -> Void = {}
    @Published var tab: Tab = .home
    @Published var confirmPrune = false
    @Published private(set) var pruneSucceeded = false
    @Published var history: [SmsMessage] = []
    @Published var searchText = "" { didSet { reloadHistory() } }
    @Published var otpOnly = false { didSet { reloadHistory() } }
    @Published private(set) var totalCount = 0
    @Published private(set) var otpCount = 0
    @Published private(set) var dailyCounts: [DailyCount] = []
    @Published var theme: ThemeChoice {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "appearance") }
    }
    @Published var codePattern: CodePattern {
        didSet {
            codePattern.save()
            notifications.setCodePattern(codePattern)
        }
    }
    @Published var blockedSenders: Set<String> = []
    @Published var blockFeedback = ""
    @Published var pairingQrText: String?
    @Published var pairingSheet: PairingSheet?
    @Published private(set) var qrExpiry: Date?
    private var shownPrompt: UUID?
    var isConnected: Bool { session.active != nil || session.noiseActive }
    var pairedPhoneLabel: String {
        if session.storageError { return "Unavailable" }
        if session.noiseActive { return "QR-verified phone" }
        if let model = session.paired?.model { return model }
        return "None"
    }
    var canStartQrPairing: Bool {
        if session.storageError || session.prunePending { return false }
        if session.paired != nil || session.prompt != nil { return false }
        if session.noiseActive || session.noiseState == .pendingApproval || session.noiseState == .handshake { return false }
        return true
    }
    init(session: Session, radio: PeripheralServing, notifications: NotificationServing, messages: MessageStore) {
        self.session = session; self.radio = radio; self.notifications = notifications; self.messages = messages
        self.theme = ThemeChoice(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system
        self.codePattern = CodePattern.load()
        radio.changed = { [weak self] in self?.objectWillChange.send() }
        notifications.changed = { [weak self] in self?.objectWillChange.send() }
        session.changed = { [weak self] in
            guard let self else { return }; self.objectWillChange.send(); self.reloadHistory()
            switch self.session.noiseState {
            case .pendingApproval:
                self.pairingSheet = .approval
                self.pairingQrText = nil; self.qrExpiry = nil
            case .handshake:
                break // QR is still showing, waiting for the phone to scan.
            case .approved, .denied, .failed, .idle:
                self.pairingSheet = nil
                self.pairingQrText = nil; self.qrExpiry = nil
            }
            guard let p = self.session.prompt else { self.shownPrompt = nil; return }
            guard self.shownPrompt != p.id else { return }; self.shownPrompt = p.id
            self.present()
        }
        session.blockResult = { [weak self] sender, ok in
            guard let self else { return }
            if ok { self.blockedSenders.insert(sender); self.blockFeedback = "Blocked \(sender)" }
            else { self.blockFeedback = "Could not block \(sender)" }
        }
        reloadHistory()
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
            pairingQrText = nil; pairingSheet = nil; return
        }
        pairingQrText = text
        qrExpiry = Date().addingTimeInterval(PairInvitation.defaultLifetime)
        pairingSheet = .qr
    }

    func cancelQrPairing() {
        // Dismissing the QR sheet tears down the pairing only while the phone has not yet been
        // verified. Once a phone has scanned and reached approval-pending (or the session is
        // established), closing the QR window must leave the approve/decline prompt live.
        if session.noiseState == .handshake || session.noiseState == .idle {
            session.cancelNoisePairing()
        }
        pairingQrText = nil; qrExpiry = nil; pairingSheet = nil
    }

    func pairingSheetDismissed() {
        // Fired when the pairing sheet is dismissed by any means (button or swipe). Only tear the
        // pairing down if the phone has not yet been verified.
        if session.noiseState == .handshake || session.noiseState == .idle {
            session.cancelNoisePairing()
        }
        pairingQrText = nil; qrExpiry = nil
    }

    func approvePhone() { session.approveNoisePairing(); pairingSheet = nil }
    func declinePhone() { session.declineNoisePairing(); pairingSheet = nil }
    var connectionText: String {
        if session.prunePending { return "Paused • prune incomplete" }
        if session.storageError { return "Keychain unavailable" }
        if session.active != nil { return "Connected • identity verified" }
        if session.noiseActive { return "Connected • QR verified" }
        if session.noiseState == .pendingApproval { return "Phone verified • approve to connect" }
        if session.paired != nil { return "Paired • waiting for phone" }
        return "Waiting for first pairing"
    }
    /// Status pill colors: container background and foreground for each connection tone.
    func connectionPalette(in palette: MuninnPalette) -> (background: Color, foreground: Color) {
        if session.prunePending || session.storageError {
            return (palette.dangerContainer, palette.onDangerContainer)
        }
        if session.active != nil || session.noiseActive {
            return (palette.accentContainer, palette.onAccentContainer)
        }
        if session.paired != nil || session.noiseState == .pendingApproval {
            return (palette.warningContainer, palette.onWarningContainer)
        }
        return (palette.surfaceVariant, palette.outline)
    }
    func reloadHistory() {
        do {
            let all = try messages.fetch(otpOnly: false, query: nil)
            totalCount = all.count
            otpCount = all.filter { $0.isOtp }.count
            history = try messages.fetch(otpOnly: otpOnly, query: searchText)
            dailyCounts = Self.dailyCounts(from: all)
        } catch { totalCount = 0; otpCount = 0; history = []; dailyCounts = [] }
    }
    /// Bucket message counts by calendar day for the last 7 days, oldest → newest, zero-filled.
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
        try? messages.delete(id: message.id); reloadHistory()
    }
    func clearAll() {
        try? messages.clearAll(); reloadHistory()
    }
    func code(for message: SmsMessage) -> String? {
        notifications.code(in: message.body) ?? message.otpCode
    }
    func copyCode(_ message: SmsMessage) {
        guard let code = code(for: message), !code.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents(); pasteboard.setString(code, forType: .string)
    }
    func copyText(_ message: SmsMessage) {
        guard !message.body.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents(); pasteboard.setString(message.body, forType: .string)
    }
    func prune() { pruneSucceeded = radio.pruneConnection() }
    @Published private(set) var copyFeedback = ""
    func copyLogs() {
        let snapshot = radio.logSnapshot(), pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copyFeedback = pasteboard.setString(snapshot, forType: .string) ? "Logs copied" : "Could not copy logs"
    }
    func copyConnectionStatus() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let pairing: String
        if session.storageError { pairing = "Keychain unavailable" }
        else if session.noiseActive { pairing = "qr-paired" }
        else if session.noiseState == .pendingApproval { pairing = "qr-pending" }
        else if session.paired != nil { pairing = "paired" }
        else { pairing = "unpaired" }
        let state = session.active != nil || session.noiseActive ? "verified" : (session.prompt == nil ? "waiting" : "awaiting approval")
        let report = "Muninn Mac \(version) | macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)\nBluetooth: \(radio.diagnosticState)\nPairing: \(pairing)\nSession: \(state)"
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report, forType: .string)
    }
}

private struct StatTile: View {
    let label: String
    let value: Int
    let icon: String
    let palette: MuninnPalette
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title3).foregroundStyle(palette.onAccentContainer)
            Text("\(value)").font(.title2.bold()).monospacedDigit().foregroundStyle(palette.onAccentContainer)
            Text(label).font(.caption).foregroundStyle(palette.onAccentContainer)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 12).fill(palette.accentContainer))
    }
}

private struct ActivityChart: View {
    let dailyCounts: [DailyCount]
    let palette: MuninnPalette
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Activity", palette: palette)
            Chart(dailyCounts) { item in
                BarMark(
                    x: .value("Day", item.day, unit: .day),
                    y: .value("Messages", item.count)
                )
                .foregroundStyle(palette.accent)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                }
            }
            .frame(height: 100)
            Text("Messages received per day (last 7 days)")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
        }
        .muninnCard(palette)
    }
}

private struct HomeView: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionCard
            HStack(spacing: 12) {
                StatTile(label: "Messages", value: model.totalCount, icon: "tray.full.fill", palette: palette)
                StatTile(label: "OTP codes", value: model.otpCount, icon: "number", palette: palette)
            }
            ActivityChart(dailyCounts: model.dailyCounts, palette: palette)
            if model.pruneSucceeded && model.session.paired == nil && model.session.prompt == nil {
                Text("Mac connection pruned. Prune Muninn on the phone too before pairing again.")
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }
        }
    }

    private var connectionCard: some View {
        let pill = model.connectionPalette(in: palette)
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Connection", palette: palette)
            HStack(spacing: 8) {
                Text(model.connectionText)
                    .font(.caption.bold())
                    .foregroundStyle(pill.foreground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(pill.background))
                Spacer(minLength: 0)
            }
            LabeledContent("Bluetooth", value: model.radio.status).foregroundStyle(palette.textPrimary)
            LabeledContent("Paired phone", value: model.pairedPhoneLabel).foregroundStyle(palette.textPrimary)
            if model.canStartQrPairing {
                Button { model.beginQrPairing() } label: {
                    Label("Pair with QR code", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
            }
        }
        .muninnCard(palette)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionCard
            notificationsCard
            appearanceCard
            diagnosticsCard
            codePatternCard
            buildFooter
        }
    }

    private var buildFooter: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return Text("Muninn \(version) (\(build)) • Built \(Self.buildDateString())")
            .font(.caption)
            .foregroundStyle(palette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
    }

    private static func buildDateString() -> String {
        guard let url = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return "unknown" }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Connection", palette: palette)
            if model.session.prunePending {
                Text("Deletion was not confirmed. Connections are blocked. Unlock your Keychain, then retry Prune connection.").foregroundStyle(palette.error)
            } else if model.session.storageError {
                Text("Cannot access the pairing credential. Unlock your Keychain, then click Restart link.").foregroundStyle(palette.error)
            }
            HStack {
                Text("If the phone cannot reconnect, restart the Bluetooth link here. Your saved pairing is kept.").font(.caption).foregroundStyle(palette.textSecondary)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    Button("Restart link") { model.radio.resetPeers() }
                        .disabled(model.session.prunePending)
                        .help("Disconnect and advertise again without forgetting your phone")
                        .buttonStyle(.bordered)
                        .tint(palette.accent)
                    Button("Prune connection…", role: .destructive) { model.confirmPrune = true }
                        .help("Remove local Muninn pairing without deleting notifications or history")
                }
            }
        }
        .muninnCard(palette)
    }

    private var notificationsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Notifications", palette: palette)
            LabeledContent("Status", value: model.notifications.status).foregroundStyle(palette.textPrimary)
            Button("Allow notifications…") { model.notifications.requestPermission() }
                .buttonStyle(.bordered)
                .tint(palette.accent)
        }
        .muninnCard(palette)
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Appearance", palette: palette)
            Picker("Theme", selection: $model.theme) {
                ForEach(ThemeChoice.allCases) { choice in Text(choice.label).tag(choice) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
        }
        .muninnCard(palette)
    }

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Diagnostics", palette: palette)
            HStack(spacing: 8) {
                Button("Copy logs") { model.copyLogs() }
                    .help("Copy the in-memory connection timeline, including events before approval. No device identifiers, message content or credentials.")
                    .buttonStyle(.bordered)
                    .tint(palette.accent)
                Button("Copy connection status") { model.copyConnectionStatus() }
                    .help("Copy only app, OS, Bluetooth and session status; excludes identifiers and messages")
                    .buttonStyle(.bordered)
                    .tint(palette.accent)
                if !model.copyFeedback.isEmpty { Text(model.copyFeedback).font(.caption).foregroundStyle(palette.textSecondary) }
            }
        }
        .muninnCard(palette)
    }

    private var codePatternCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Code pattern", palette: palette)
            Picker("Type", selection: $model.codePattern.type) {
                ForEach(CodePatternType.allCases) { type in Text(type.label).tag(type) }
            }.pickerStyle(.menu).frame(width: 300)
            TextField("Pattern", text: $model.codePattern.pattern).textFieldStyle(.roundedBorder)
            Text("Exact matches the literal text (case-insensitive ignores letter case). Wildcard uses the first * as the captured code — a non-empty run. Regex uses capture group 1 when present, otherwise the whole first match.")
                .font(.caption).foregroundStyle(palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .muninnCard(palette)
    }
}

private struct MessagesSection: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette
    @State private var copiedId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Messages", palette: palette)
            HStack(spacing: 12) {
                TextField("Search sender or body", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                Toggle("OTP only", isOn: $model.otpOnly)
                    .toggleStyle(.checkbox)
                    .foregroundStyle(palette.textPrimary)
            }
            if !model.blockFeedback.isEmpty {
                Text(model.blockFeedback).font(.caption).foregroundStyle(palette.textSecondary)
            }
            if model.history.isEmpty {
                Text("No messages yet. Messages received from your paired phone appear here.")
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.history) { message in
                        messageRow(message)
                        Divider()
                    }
                }.padding(6)
            }
            HStack {
                Spacer()
                Button("Clear all", role: .destructive) { model.clearAll() }.disabled(model.history.isEmpty)
            }
        }
        .muninnCard(palette)
    }

    private func messageRow(_ message: SmsMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(message.sender).font(.headline).foregroundStyle(palette.textPrimary)
                Text(Date(timeIntervalSince1970: TimeInterval(message.deliveredAt)), style: .time)
                    .font(.caption).foregroundStyle(palette.textSecondary)
                Text(message.body).foregroundStyle(palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Button { model.block(message) } label: {
                    if model.blockedSenders.contains(message.sender) {
                        Label("Blocked", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("Block", systemImage: "nosign")
                    }
                }
                .help("Stop this sender on your phone")
                .buttonStyle(.bordered).tint(palette.accent)
                .disabled(model.blockedSenders.contains(message.sender) || !model.isConnected)
                if let code = model.code(for: message) {
                    Button {
                        model.copyCode(message); copiedId = message.id
                    } label: {
                        Label("\"\(code)\"", systemImage: copiedId == message.id ? "checkmark" : "doc.on.doc").monospacedDigit()
                    }.help("Copy the code").accessibilityLabel("Copy code \(code)")
                    .buttonStyle(.bordered).tint(palette.accent)
                }
                Button { model.copyText(message) } label: {
                    Label("Copy text", systemImage: "doc.on.doc")
                }.help("Copy the whole message")
                .buttonStyle(.bordered).tint(palette.accent)
                Button(role: .destructive) { model.delete(message) } label: {
                    Image(systemName: "trash")
                }.help("Delete this message")
            }
        }
    }
}

struct PairingQrView: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette

    var body: some View {
        VStack(spacing: 14) {
            Text("Pair with QR code").font(.title2.bold()).foregroundStyle(palette.textPrimary)
            if let text = model.pairingQrText, let qr = QRCodeRenderer.image(for: text, scale: 8) {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
            } else {
                Text("Could not generate the QR code.").foregroundStyle(palette.textSecondary)
            }
            Text("In Muninn on your Android phone, tap Scan Mac QR code and point it at this code.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 280)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = Int(model.qrExpiry?.timeIntervalSince(context.date) ?? 0)
                Text("Expires in \(max(remaining, 0))s")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(remaining > 10 ? palette.textSecondary : palette.error)
            }
            Button("Cancel") { model.cancelQrPairing() }
                .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(width: 320)
        .background(palette.background)
    }
}

struct NoiseApprovalView: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette

    var body: some View {
        VStack(spacing: 14) {
            Text("Pairing request").font(.title2.bold()).foregroundStyle(palette.textPrimary)
            Text("A phone scanned your QR code and verified its identity.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.textPrimary)
            Text("Only approve if you just started pairing on this phone.")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("Decline") { model.declinePhone() }.buttonStyle(.bordered)
                Button("Approve phone") { model.approvePhone() }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
            }
        }
        .padding(24)
        .frame(width: 320)
        .background(palette.background)
    }
}

struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: MuninnPalette { MuninnPalette.resolve(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            header
            pairingPrompt
            tabBar
            Rectangle().fill(palette.border).frame(height: 1)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 540)
        .background(palette.background)
        .sheet(item: $model.pairingSheet, onDismiss: { model.pairingSheetDismissed() }) { sheet in
            switch sheet {
            case .qr: PairingQrView(model: model, palette: palette)
            case .approval: NoiseApprovalView(model: model, palette: palette)
            }
        }
        .alert("Prune connection on this Mac?", isPresented: $model.confirmPrune) {
            Button("Cancel", role: .cancel) {}; Button("Prune connection", role: .destructive) { model.prune() }
        } message: { Text("This disconnects Muninn, cancels pending requests, and deletes this Mac’s saved phone pairing. Notifications and history are kept. Prune Muninn on the phone too, then pair again.") }
        .preferredColorScheme(model.theme.colorScheme)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label("Muninn", systemImage: "antenna.radiowaves.left.and.right")
                .font(.title2.bold())
                .foregroundStyle(palette.textPrimary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var pairingPrompt: some View {
        if let prompt = model.session.prompt {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Pairing request", palette: palette)
                Text("Phone: \(prompt.model)").bold().foregroundStyle(palette.textPrimary)
                Text("Link session: \(prompt.central.uuidString)").font(.caption.monospaced()).foregroundStyle(palette.textSecondary)
                Text("Only accept if you just started pairing on this phone. The phone reports its own model.").foregroundStyle(palette.textSecondary)
                HStack {
                    Button("Deny") { model.session.answer(prompt.id, accept: false) }
                        .buttonStyle(.bordered)
                    Button("Accept phone") { model.session.answer(prompt.id, accept: true) }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                }
            }
            .muninnCard(palette)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases) { tab in
                Button {
                    model.tab = tab
                } label: {
                    Label(tab.label, systemImage: tab.systemImage)
                        .font(.subheadline.weight(model.tab == tab ? .semibold : .regular))
                        .foregroundStyle(model.tab == tab ? palette.accent : palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9)
                                .fill(model.tab == tab ? palette.accentContainer : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        switch model.tab {
        case .home: HomeView(model: model, palette: palette)
        case .messages: MessagesSection(model: model, palette: palette)
        case .settings: SettingsView(model: model, palette: palette)
        }
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var item: NSStatusItem!
    private var model: DashboardModel!
    static func databasePath() -> String {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Muninn", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("messages.sqlite3").path
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let journal = ConnectionJournal(), notifications = TestNotifications()
        let messages: MessageStore = (try? SQLiteMessageStore(path: Self.databasePath())) ?? InMemoryMessageStore()
        let session = Session(store: KeychainStore(), notifications: notifications, pruneGuard: DefaultsPruneGuard(), trace: { event, link, code in
            journal.add(.pairing,event,link:link,code.map { [(.errorCode,$0)] } ?? [])
        }, messages: messages, smsSink: notifications)
        let peripheral = Peripheral(session: session, journal: journal)
        model = DashboardModel(session: session, radio: peripheral, notifications: notifications, messages: messages)
        window = NSWindow(contentViewController: NSHostingController(rootView: Dashboard(model: model)))
        window.title = "Muninn"; window.styleMask = [.titled, .closable, .miniaturizable]; window.isReleasedWhenClosed = false; window.center()
        model.present = { [weak self] in
            guard let self, let prompt = self.model.session.prompt else { return }
            let link = prompt.central
            journal.add(.pairing,"approval.window_requested",link:link); self.show()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                journal.add(.pairing,"approval.window_observed",link:link,[(.visible,self.window.isVisible ? 1 : 0),(.keyWindow,self.window.isKeyWindow ? 1 : 0)])
            }
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button { MenuBarIcon.configure(button) }
        let menu = NSMenu(); let open = menu.addItem(withTitle: "Open Muninn", action: #selector(show), keyEquivalent: ""); open.target = self
        menu.addItem(.separator()); menu.addItem(withTitle: "Quit Muninn", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); item.menu = menu
        peripheral.start(); show()
    }
    @objc func show() { model.notifications.refresh(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidBecomeActive(_ notification: Notification) { model?.notifications.refresh() }
}
@main
struct MuninnApp {
    static func main() {
        let app = NSApplication.shared; let delegate = AppDelegate(); app.delegate = delegate; app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
