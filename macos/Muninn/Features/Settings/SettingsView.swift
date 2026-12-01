import SwiftUI

struct SettingsView: View {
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
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attributes[.modificationDate] as? Date else { return "unknown" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Connection", palette: palette)
            if model.session.prunePending {
                Text("Deletion was not confirmed. Connections are blocked. Unlock your Keychain, then retry Prune connection.")
                    .foregroundStyle(palette.error)
            } else if model.session.storageError {
                Text("Cannot access the pairing credential. Unlock your Keychain, then click Restart link.")
                    .foregroundStyle(palette.error)
            }
            HStack {
                Text("If the phone cannot reconnect, restart the Bluetooth link here. Your saved pairing is kept.")
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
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
                if !model.copyFeedback.isEmpty {
                    Text(model.copyFeedback).font(.caption).foregroundStyle(palette.textSecondary)
                }
            }
        }
        .muninnCard(palette)
    }

    private var codePatternCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Code pattern", palette: palette)
            Picker("Type", selection: $model.codePattern.type) {
                ForEach(CodePatternType.allCases) { type in Text(type.label).tag(type) }
            }
            .pickerStyle(.menu)
            .frame(width: 300)
            Text("Exact matches the literal text (case-insensitive ignores letter case). Wildcard uses the first * as the captured code — a non-empty run. Regex uses capture group 1 when present, otherwise the whole first match.")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .muninnCard(palette)
    }
}
