import SwiftUI

extension Color {
    /// Construct an sRGB color from a 0xRRGGBB literal.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: 1
        )
    }
}

/// The Android visual identity: green accent over warm-neutral surfaces.
struct MuninnPalette {
    let background: Color
    let surface: Color
    let surfaceVariant: Color
    let textPrimary: Color
    let textSecondary: Color
    let accent: Color
    let onAccent: Color
    let accentContainer: Color
    let onAccentContainer: Color
    let error: Color
    let dangerContainer: Color
    let onDangerContainer: Color
    let warning: Color
    let warningContainer: Color
    let onWarningContainer: Color
    let border: Color
    let outline: Color

    static let light = MuninnPalette(
        background: Color(hex: 0xF2F5F1),
        surface: Color(hex: 0xFFFFFF),
        surfaceVariant: Color(hex: 0xE7EDE9),
        textPrimary: Color(hex: 0x17251F),
        textSecondary: Color(hex: 0x5F6E67),
        accent: Color(hex: 0x2E7D5B),
        onAccent: Color(hex: 0xFFFFFF),
        accentContainer: Color(hex: 0xBFE8D2),
        onAccentContainer: Color(hex: 0x0B3B28),
        error: Color(hex: 0xB3261E),
        dangerContainer: Color(hex: 0xF9DEDC),
        onDangerContainer: Color(hex: 0x60140F),
        warning: Color(hex: 0x8A5A00),
        warningContainer: Color(hex: 0xF5E0B7),
        onWarningContainer: Color(hex: 0x4A2E00),
        border: Color(hex: 0xDCE3DE),
        outline: Color(hex: 0x7A8780)
    )

    static let dark = MuninnPalette(
        background: Color(hex: 0x0E1412),
        surface: Color(hex: 0x18201C),
        surfaceVariant: Color(hex: 0x22302A),
        textPrimary: Color(hex: 0xE3EAE6),
        textSecondary: Color(hex: 0xA3B1AA),
        accent: Color(hex: 0x5CC18B),
        onAccent: Color(hex: 0x06271A),
        accentContainer: Color(hex: 0x1E4A36),
        onAccentContainer: Color(hex: 0xA5EBC2),
        error: Color(hex: 0xFF8A80),
        dangerContainer: Color(hex: 0x481612),
        onDangerContainer: Color(hex: 0xFFB4AB),
        warning: Color(hex: 0xF2BD57),
        warningContainer: Color(hex: 0x3E2C00),
        onWarningContainer: Color(hex: 0xFFDE9E),
        border: Color(hex: 0x2A3630),
        outline: Color(hex: 0x8C9992)
    )

    static func resolve(_ scheme: ColorScheme) -> MuninnPalette {
        scheme == .dark ? .dark : .light
    }
}

/// Small uppercase accent section header, matching the Android look.
struct SectionHeader: View {
    let title: String
    let palette: MuninnPalette

    var body: some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(palette.accent)
            .textCase(.uppercase)
            .tracking(1.2)
    }
}

extension View {
    /// Rounded surface card with a subtle border, used for grouped content.
    func muninnCard(_ palette: MuninnPalette, cornerRadius: CGFloat = 12) -> some View {
        self
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(palette.border, lineWidth: 1))
    }
}
