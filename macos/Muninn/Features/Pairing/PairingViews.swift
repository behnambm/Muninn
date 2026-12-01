import AppKit
import SwiftUI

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
