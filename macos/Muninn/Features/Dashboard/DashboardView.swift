import AppKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var hoveredTab: DashboardTab?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: MuninnPalette { MuninnPalette.resolve(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            header
            pairingPrompt
            tabBar
            Rectangle().fill(palette.border).frame(height: 1)
            ScrollView {
                content
                    .id(model.tab)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
        .background(palette.background)
        .sheet(item: $model.pairingSheet, onDismiss: { model.pairingSheetDismissed() }) { sheet in
            switch sheet {
            case .qr: PairingQrView(model: model, palette: palette)
            case .approval: NoiseApprovalView(model: model, palette: palette)
            }
        }
        .alert("Prune connection on this Mac?", isPresented: $model.confirmPrune) {
            Button("Cancel", role: .cancel) { }
            Button("Prune connection", role: .destructive) { model.prune() }
        } message: {
            Text("This disconnects Muninn, cancels pending requests, and deletes this Mac’s saved phone pairing. Notifications and history are kept. Prune Muninn on the phone too, then pair again.")
        }
        .preferredColorScheme(model.theme.colorScheme)
    }


    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
            Text("Muninn")
                .font(.title2.bold())
                .foregroundStyle(palette.textPrimary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var pairingPrompt: some View {
        if let prompt = model.session.prompt {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Pairing request", palette: palette)
                Text("Phone: \(prompt.model)").bold().foregroundStyle(palette.textPrimary)
                Text("Link session: \(prompt.central.uuidString)")
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.textSecondary)
                Text("Only accept if you just started pairing on this phone. The phone reports its own model.")
                    .foregroundStyle(palette.textSecondary)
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

    private func tabFill(_ tab: DashboardTab) -> Color {
        if model.tab == tab { return palette.accentContainer }
        if hoveredTab == tab { return palette.surfaceVariant }
        return .clear
    }

    private func tabForeground(_ tab: DashboardTab) -> Color {
        if model.tab == tab { return palette.accent }
        return hoveredTab == tab ? palette.textPrimary : palette.textSecondary
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(DashboardTab.allCases) { tab in
                Button {
                    model.tab = tab
                } label: {
                    Label(tab.label, systemImage: tab.systemImage)
                        .font(.subheadline.weight(model.tab == tab ? .semibold : .regular))
                        .foregroundStyle(tabForeground(tab))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 6)
                        .background(RoundedRectangle(cornerRadius: 9).fill(tabFill(tab)))
                        // Make the whole highlighted area clickable, not just the text glyphs.
                        .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .help("Open the \(tab.label) tab")
                .onHover { inside in
                    hoveredTab = inside ? tab : (hoveredTab == tab ? nil : hoveredTab)
                }
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredTab)
        .animation(.easeOut(duration: 0.15), value: model.tab)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .onHover { inside in
            if !inside { hoveredTab = nil }
        }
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
