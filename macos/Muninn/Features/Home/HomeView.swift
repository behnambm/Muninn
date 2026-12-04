import Charts
import SwiftUI

/// Dictator stat tile: sunken monochrome surface, tabular 16pt value over 11pt caption.
private struct StatTile: View {
    let label: String
    let value: Int
    let icon: String
    let palette: MuninnPalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.caption).foregroundStyle(palette.textSecondary)
            Text("\(value)")
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
                .contentTransition(.numericText())
            Text(label).font(.caption2).foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(palette.surfaceVariant))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: value)
    }
}

private struct ActivityChart: View {
    let dailyCounts: [DailyCount]
    let palette: MuninnPalette

    @State private var hoveredIndex: Int?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hoveredCount: DailyCount? {
        guard let hoveredIndex, dailyCounts.indices.contains(hoveredIndex) else { return nil }
        return dailyCounts[hoveredIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SectionHeader(title: "Activity", palette: palette)
                Spacer(minLength: 0)
                if let hoveredCount {
                    Text("\(weekday(hoveredCount.day)) · \(countLabel(hoveredCount.count))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
            }
            Chart {
                ForEach(Array(dailyCounts.enumerated()), id: \.element.id) { index, item in
                    BarMark(
                        x: .value("Day", item.day, unit: .day),
                        y: .value("Messages", item.count)
                    )
                    .foregroundStyle(palette.accent.opacity(hoveredIndex == nil || hoveredIndex == index ? 1 : 0.35))
                    .annotation(position: .top, spacing: 2) {
                        if hoveredIndex == index {
                            Text("\(item.count)")
                                .font(.caption2.bold())
                                .monospacedDigit()
                                .foregroundStyle(palette.textPrimary)
                        }
                    }
                }
                if let hoveredIndex, dailyCounts.indices.contains(hoveredIndex) {
                    RuleMark(x: .value("Day", dailyCounts[hoveredIndex].day, unit: .day))
                        .foregroundStyle(palette.border)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let frame = geometry[proxy.plotAreaFrame]
                                guard frame.width > 0, frame.contains(location) else {
                                    hoveredIndex = nil
                                    return
                                }
                                let relative = (location.x - frame.minX) / frame.width
                                let slot = Int((relative * CGFloat(dailyCounts.count)).rounded(.down))
                                hoveredIndex = min(max(slot, 0), max(dailyCounts.count - 1, 0))
                            case .ended:
                                hoveredIndex = nil
                            }
                        }
                }
            }
            .frame(height: 110)
            Text("Messages received per day (last 7 days). Hover a bar for its count.")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
        }
        .muninnCard(palette)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredIndex)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: dailyCounts)
    }

    private func weekday(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }

    private func countLabel(_ count: Int) -> String {
        "\(count) \(count == 1 ? "message" : "messages")"
    }
}

struct HomeView: View {
    @ObservedObject var model: DashboardModel
    let palette: MuninnPalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.totalCount)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.otpCount)
    }

    /// Expanding, fading ring around the status dot; restarts each time it appears.
    private struct WaitingRing: View {
        let color: Color
        let animate: Bool
        @State private var pulse = false

        var body: some View {
            Circle()
                .stroke(color, lineWidth: 1)
                .frame(width: 15, height: 15)
                .scaleEffect(pulse ? 2.1 : 1.0)
                .opacity(pulse ? 0 : 0.55)
                .onAppear {
                    guard animate else { return }
                    withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
                        pulse = true
                    }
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

    /// Status is recognizable at a glance: icon + color, not only the text label.
    private var connectionIcon: String {
        switch model.connectionTone {
        case .error: "exclamationmark.triangle.fill"
        case .connected: "checkmark.circle.fill"
        case .waiting: "clock.fill"
        case .idle: "circle.dashed"
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Connection", palette: palette)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ZStack {
                        // Dictator busy pulse: expanding, fading ring only while waiting.
                        if model.connectionTone == .waiting {
                            WaitingRing(color: palette.warning, animate: !reduceMotion)
                        }
                        Image(systemName: connectionIcon)
                            .font(.caption.bold())
                            .accessibilityHidden(true)
                    }
                    Text(model.connectionText)
                        .font(.caption.bold())
                        .contentTransition(.opacity)
                }
                .foregroundStyle(connectionPillColors.foreground)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(connectionPillColors.background))
                .accessibilityLabel("Connection status: \(model.connectionText)")
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.connectionText)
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
