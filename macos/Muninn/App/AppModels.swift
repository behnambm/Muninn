import SwiftUI

enum ThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum ConnectionTone: Equatable {
    case error
    case connected
    case waiting
    case idle
}

enum DashboardTab: String, CaseIterable, Identifiable {
    case home, messages, settings

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .messages: "message.fill"
        case .settings: "gearshape.fill"
        }
    }
}

struct DailyCount: Identifiable, Equatable {
    let day: Date
    let count: Int
    var id: Date { day }
}

enum PairingSheet: Identifiable {
    case qr
    case approval

    var id: Int {
        switch self {
        case .qr: 0
        case .approval: 1
        }
    }
}
