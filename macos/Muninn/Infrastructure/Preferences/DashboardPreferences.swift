import Foundation

/// User-owned dashboard settings, isolated from the view model and system defaults.
protocol DashboardPreferences {
    func loadTheme() -> ThemeChoice
    func saveTheme(_ theme: ThemeChoice)
    func loadCodePatterns() -> [CodePattern]
    func saveCodePatterns(_ patterns: [CodePattern])
}

final class UserDefaultsDashboardPreferences: DashboardPreferences {
    private enum Key {
        static let appearance = "appearance"
        /// Pre-1.1 payload: a single `{type, pattern}` object under `codePattern`.
        static let legacyCodePattern = "codePattern"
        /// Current payload: a `[{id, type, pattern}]` array under `codePatterns`.
        static let codePatterns = "codePatterns"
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

    func loadCodePatterns() -> [CodePattern] {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: Key.codePatterns),
           let patterns = try? decoder.decode([CodePattern].self, from: data) {
            return patterns
        }
        // Migration: the old single pattern becomes the first entry of the new list. The decoder
        // supplies a fresh id, and persisting under the new key keeps that identity stable.
        if let data = defaults.data(forKey: Key.legacyCodePattern),
           let legacy = try? decoder.decode(CodePattern.self, from: data) {
            let migrated = [legacy]
            saveCodePatterns(migrated)
            return migrated
        }
        return [.defaultPattern]
    }

    func saveCodePatterns(_ patterns: [CodePattern]) {
        guard let data = try? JSONEncoder().encode(patterns) else { return }
        defaults.set(data, forKey: Key.codePatterns)
    }
}
