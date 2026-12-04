import SwiftUI

struct MessagesSection: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette
    @State private var copiedId: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            if let error = model.historyError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(palette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.blockFeedback.isEmpty {
                Text(model.blockFeedback).font(.caption).foregroundStyle(palette.textSecondary)
            }
            if model.history.isEmpty && model.historyError == nil {
                Text("No messages yet. Messages received from your paired phone appear here.")
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            } else if !model.history.isEmpty {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.history) { message in
                        messageRow(message)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        Divider()
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.history)
                .padding(6)
            }
            HStack {
                Spacer()
                Button("Clear all", role: .destructive) { model.clearAll() }
                    .disabled(model.history.isEmpty)
            }
        }
        .muninnCard(palette)
    }

    private func messageRow(_ message: SmsMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(message.sender).font(.headline).foregroundStyle(palette.textPrimary)
                Text(Date(timeIntervalSince1970: TimeInterval(message.deliveredAt)), style: .time)
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                Text(message.body)
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Button {
                    model.block(message)
                } label: {
                    if model.blockedSenders.contains(message.sender) {
                        Label("Blocked", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("Block", systemImage: "nosign")
                    }
                }
                .help("Stop this sender on your phone")
                .buttonStyle(.bordered)
                .tint(palette.textPrimary)
                .disabled(model.blockedSenders.contains(message.sender) || !model.isConnected)

                if let code = model.code(for: message) {
                    Button {
                        model.copyCode(message)
                        copiedId = message.id
                    } label: {
                        Label("\"\(code)\"", systemImage: copiedId == message.id ? "checkmark" : "doc.on.doc")
                            .monospacedDigit()
                    }
                    .help("Copy the code")
                    .accessibilityLabel("Copy code \(code)")
                    .buttonStyle(.bordered)
                    .tint(palette.textPrimary)
                }

                Button { model.copyText(message) } label: {
                    Label("Copy text", systemImage: "doc.on.doc")
                }
                .help("Copy the whole message")
                .buttonStyle(.bordered)
                .tint(palette.textPrimary)

                Button(role: .destructive) { model.delete(message) } label: {
                    Image(systemName: "trash")
                }
                .help("Delete this message")
            }
        }
    }
}
