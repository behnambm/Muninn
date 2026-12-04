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
            starLink
            buildFooter
        }
        .onDisappear { model.removeBlankCodePatterns() }
    }

    private var buildFooter: some View {
        Text("Muninn \(Self.appVersion)")
            .font(.caption)
            .foregroundStyle(palette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    private var starLink: some View {
        Link(destination: URL(string: "https://github.com/behnambm/Muninn")!) {
            Label("Star Muninn on GitHub", systemImage: "star.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12).fill(palette.surfaceVariant))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.border, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help("Open the Muninn repository on GitHub")
        .padding(.top, 4)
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
                        .tint(palette.textPrimary)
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
                .tint(palette.textPrimary)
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
                    .tint(palette.textPrimary)
                Button("Copy connection status") { model.copyConnectionStatus() }
                    .help("Copy only app, OS, Bluetooth and session status; excludes identifiers and messages")
                    .buttonStyle(.bordered)
                    .tint(palette.textPrimary)
                if !model.copyFeedback.isEmpty {
                    Text(model.copyFeedback).font(.caption).foregroundStyle(palette.textSecondary)
                }
            }
        }
        .muninnCard(palette)
    }

    private var codePatternCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Code pattern", palette: palette)
            Text("First matching pattern wins. Regex uses capture group 1 when present, otherwise the whole first match. Wildcard uses the first * as the captured code — a non-empty run. Exact matches the literal text; the case-insensitive type ignores letter case.")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.codePatterns.isEmpty {
                Text("No patterns configured — Muninn falls back to the code your phone reports for OTP messages.")
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($model.codePatterns) { entry in
                        patternRow(entry)
                    }
                }
            }
            Button { model.addCodePattern() } label: {
                Label("Add pattern", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .tint(palette.textPrimary)
        }
        .muninnCard(palette)
    }

    /// Edits one entry in place; the binding writes straight back into `model.codePatterns`.
    private func patternRow(_ entry: Binding<CodePattern>) -> some View {
        let pattern = entry.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Picker("Type", selection: entry.type) {
                    ForEach(CodePatternType.allCases) { type in
                        Text(type.label).tag(type)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(minWidth: 170, alignment: .leading)

                TextField("Pattern", text: entry.pattern)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(maxWidth: .infinity)

                Button { model.removeCodePattern(id: pattern.id) } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(palette.error)
                }
                .buttonStyle(.borderless)
                .help("Remove this pattern")
            }
            if pattern.hasInvalidRegex {
                Text("Invalid regular expression — this pattern never matches until it compiles.")
                    .font(.caption)
                    .foregroundStyle(palette.error)
            }
        }
    }
}
