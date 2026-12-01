import Foundation

/// User-owned dashboard settings, isolated from the view model and system defaults.
protocol DashboardPreferences {
    func loadTheme() -> ThemeChoice
    func saveTheme(_ theme: ThemeChoice)
    func loadCodePattern() -> CodePattern
    func saveCodePattern(_ pattern: CodePattern)
}

final class UserDefaultsDashboardPreferences: DashboardPreferences {
    private enum Key {
        static let appearance = "appearance"
        static let codePattern = "codePattern"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadTheme() -> ThemeChoice {
        ThemeChoice(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system
    }

    func saveTheme(_ theme: ThemeChoice) {
        defaults.set(theme.rawValue, forKey: Key.appearance)
    }

    func loadCodePattern() -> CodePattern {
        guard let data = defaults.data(forKey: Key.codePattern),
              let pattern = try? JSONDecoder().decode(CodePattern.self, from: data) else {
            return .defaultPattern
        }
        return pattern
    }

    func saveCodePattern(_ pattern: CodePattern) {
        guard let data = try? JSONEncoder().encode(pattern) else { return }
        defaults.set(data, forKey: Key.codePattern)
    }
}
