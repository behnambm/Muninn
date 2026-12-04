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

/// Dictator design language: monochrome surfaces (canvas/card/sunken), grayscale text, and
/// hue reserved for state only — accent (busy/action), mint (ready), amber (warning),
/// rose (error). Container fields are the hue at 15% over the card surface.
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

    // Dictator tokens: canvas #F3F3F3, card #FFFFFF, sunken #EFEFEF, ink #000, secondary #7A7A7A.
    // Hues: accent #299EF2, rose #F55C6B, amber #FAB033. Containers = 15% hue over card.
    static let light = MuninnPalette(
        background: Color(hex: 0xF3F3F3),
        surface: Color(hex: 0xFFFFFF),
        surfaceVariant: Color(hex: 0xEFEFEF),
        textPrimary: Color(hex: 0x000000),
        textSecondary: Color(hex: 0x7A7A7A),
        accent: Color(hex: 0x299EF2),
        onAccent: Color(hex: 0xFFFFFF),
        accentContainer: Color(hex: 0xDFF0FD),
        onAccentContainer: Color(hex: 0x299EF2),
        error: Color(hex: 0xF55C6B),
        dangerContainer: Color(hex: 0xFDE7E9),
        onDangerContainer: Color(hex: 0xF55C6B),
        warning: Color(hex: 0xFAB033),
        warningContainer: Color(hex: 0xFEF3E0),
        onWarningContainer: Color(hex: 0xFAB033),
        border: Color(hex: 0xE3E3E3),
        outline: Color(hex: 0xA0A0A0)
    )

    // Dictator dark: canvas #000, card #121212, sunken #1F1F1F, ink #FFF, secondary #8A8A8A.
    static let dark = MuninnPalette(
        background: Color(hex: 0x000000),
        surface: Color(hex: 0x121212),
        surfaceVariant: Color(hex: 0x1F1F1F),
        textPrimary: Color(hex: 0xFFFFFF),
        textSecondary: Color(hex: 0x8A8A8A),
        accent: Color(hex: 0x299EF2),
        onAccent: Color(hex: 0xFFFFFF),
        accentContainer: Color(hex: 0x152734),
        onAccentContainer: Color(hex: 0x299EF2),
        error: Color(hex: 0xF55C6B),
        dangerContainer: Color(hex: 0x341D1F),
        onDangerContainer: Color(hex: 0xF55C6B),
        warning: Color(hex: 0xFAB033),
        warningContainer: Color(hex: 0x352A17),
        onWarningContainer: Color(hex: 0xFAB033),
        border: Color(hex: 0x262626),
        outline: Color(hex: 0x6E6E6E)
    )

    static func resolve(_ scheme: ColorScheme) -> MuninnPalette {
        scheme == .dark ? .dark : .light
    }
}

/// Small uppercase section header, monochrome per Dictator — hue never decorates.
struct SectionHeader: View {
    let title: String
    let palette: MuninnPalette

    var body: some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(palette.textSecondary)
            .textCase(.uppercase)
            .tracking(1.2)
    }
}

extension View {
    /// Rounded surface card with a border (no shadow), used for grouped content.
    func muninnCard(_ palette: MuninnPalette, cornerRadius: CGFloat = 16) -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(palette.border, lineWidth: 1))
    }
}
