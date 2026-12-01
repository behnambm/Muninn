import SwiftUI

struct DashboardView: View {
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
            Button("Cancel", role: .cancel) { }
            Button("Prune connection", role: .destructive) { model.prune() }
        } message: {
            Text("This disconnects Muninn, cancels pending requests, and deletes this Mac’s saved phone pairing. Notifications and history are kept. Prune Muninn on the phone too, then pair again.")
        }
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

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(DashboardTab.allCases) { tab in
                Button { model.tab = tab } label: {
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
