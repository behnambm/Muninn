import Charts
import SwiftUI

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

struct HomeView: View {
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
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    private var connectionPillColors: (background: Color, foreground: Color) {
        switch model.connectionTone {
        case .error: (palette.dangerContainer, palette.onDangerContainer)
        case .connected: (palette.accentContainer, palette.onAccentContainer)
        case .waiting: (palette.warningContainer, palette.onWarningContainer)
        case .idle: (palette.surfaceVariant, palette.outline)
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Connection", palette: palette)
            HStack(spacing: 8) {
                Text(model.connectionText)
                    .font(.caption.bold())
                    .foregroundStyle(connectionPillColors.foreground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(connectionPillColors.background))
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
