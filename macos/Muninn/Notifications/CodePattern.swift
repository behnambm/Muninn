import Foundation

/// How a configured pattern locates the code inside a message body.
enum CodePatternType: String, Codable, CaseIterable, Identifiable {
    case exact, exactInsensitive, wildcard, regex
    var id: String { rawValue }
    var label: String {
        switch self {
        case .exact: return "Exact (case-sensitive)"
        case .exactInsensitive: return "Exact (case-insensitive)"
        case .wildcard: return "Wildcard"
        case .regex: return "Regex"
        }
    }
}

/// A user-configurable code definition, persisted in UserDefaults.
struct CodePattern: Codable, Equatable {
    var type: CodePatternType
    var pattern: String

    static let defaultPattern = CodePattern(type: .regex, pattern: #"(?<!\p{Nd})[0-9]{6}(?!\p{Nd})"#)
    static let userDefaultsKey = "codePattern"

    static func load() -> CodePattern {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
              let decoded = try? JSONDecoder().decode(CodePattern.self, from: data) else { return defaultPattern }
        return decoded
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.userDefaultsKey)
        }
    }
}

/// Detects the code that a `CodePattern` describes. Regex uses capture group 1 when present,
/// otherwise the whole first match. Wildcard treats the first `*` as the captured code.
final class ConfigurableCodeDetector: CodeDetecting {
    private let pattern: CodePattern
    init(pattern: CodePattern) { self.pattern = pattern }

    func codeRange(in body: String) -> Range<String.Index>? {
        switch pattern.type {
        case .exact: return body.range(of: pattern.pattern)
        case .exactInsensitive: return body.range(of: pattern.pattern, options: .caseInsensitive)
        case .wildcard: return wildcardRange(in: body)
        case .regex: return regexRange(in: body)
        }
    }

    private func wildcardRange(in body: String) -> Range<String.Index>? {
        guard let star = pattern.pattern.firstIndex(of: "*") else { return body.range(of: pattern.pattern) }
        let prefix = String(pattern.pattern[..<star])
        let suffix = String(pattern.pattern[pattern.pattern.index(after: star)...])
        var lowerBound = body.startIndex
        if !prefix.isEmpty {
            guard let prefixRange = body.range(of: prefix, options: .caseInsensitive) else { return nil }
            lowerBound = prefixRange.upperBound
        }
        var upperBound = body.endIndex
        if !suffix.isEmpty {
            guard let suffixRange = body.range(of: suffix, range: lowerBound..<body.endIndex) else { return nil }
            upperBound = suffixRange.lowerBound
        }
        guard lowerBound < upperBound else { return nil } // `*` captures a non-empty run
        return lowerBound..<upperBound
    }

    private func regexRange(in body: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern.pattern) else { return nil }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        guard let match = regex.firstMatch(in: body, options: [], range: range) else { return nil }
        if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
            return Range(match.range(at: 1), in: body)
        }
        return Range(match.range(at: 0), in: body)
    }
}
