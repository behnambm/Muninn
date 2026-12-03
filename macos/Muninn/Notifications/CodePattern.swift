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

/// A user-configurable code definition. Persistence belongs to the preferences adapter.
struct CodePattern: Codable, Equatable, Identifiable {
    /// Stable identity so SwiftUI list editing keeps each row attached to its entry.
    let id: UUID
    var type: CodePatternType
    var pattern: String

    init(id: UUID = UUID(), type: CodePatternType, pattern: String) {
        self.id = id
        self.type = type
        self.pattern = pattern
    }

    /// Blank entries match nothing; they are skipped by the detector and pruned by the settings UI.
    var isBlank: Bool { pattern.isEmpty }

    /// Regex entries should surface a validation hint instead of silently never matching.
    var hasInvalidRegex: Bool {
        guard type == .regex, !pattern.isEmpty else { return false }
        return (try? NSRegularExpression(pattern: pattern)) == nil
    }

    /// A fresh, empty regex entry for the "Add pattern" action.
    static var newPattern: CodePattern { CodePattern(type: .regex, pattern: "") }

    static let defaultPattern = CodePattern(type: .regex, pattern: #"(?<!\p{Nd})[0-9]{6}(?!\p{Nd})"#)

    private enum CodingKeys: String, CodingKey { case id, type, pattern }

    /// Legacy persistence stored a single `{type, pattern}` object without an id, so a missing id is
    /// not an error: the decoded entry gets a fresh identity.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        type = try container.decode(CodePatternType.self, forKey: .type)
        pattern = try container.decode(String.self, forKey: .pattern)
    }
}

/// Detects the code that the configured patterns describe, in order: the first pattern that matches
/// wins. Regex uses capture group 1 when present, otherwise the whole first match. Wildcard treats
/// the first `*` as the captured code. Blank patterns are ignored.
final class ConfigurableCodeDetector: CodeDetecting {
    private let patterns: [CodePattern]

    init(patterns: [CodePattern]) { self.patterns = patterns }
    convenience init(pattern: CodePattern) { self.init(patterns: [pattern]) }

    func codeRange(in body: String) -> Range<String.Index>? {
        for pattern in patterns {
            if let range = Self.range(for: pattern, in: body) { return range }
        }
        return nil
    }

    private static func range(for pattern: CodePattern, in body: String) -> Range<String.Index>? {
        guard !pattern.pattern.isEmpty else { return nil } // an empty pattern would match an empty range
        switch pattern.type {
        case .exact: return body.range(of: pattern.pattern)
        case .exactInsensitive: return body.range(of: pattern.pattern, options: .caseInsensitive)
        case .wildcard: return wildcardRange(for: pattern, in: body)
        case .regex: return regexRange(for: pattern, in: body)
        }
    }

    private static func wildcardRange(for pattern: CodePattern, in body: String) -> Range<String.Index>? {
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

    private static func regexRange(for pattern: CodePattern, in body: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern.pattern) else { return nil }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        guard let match = regex.firstMatch(in: body, options: [], range: range) else { return nil }
        if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
            return Range(match.range(at: 1), in: body)
        }
        return Range(match.range(at: 0), in: body)
    }
}
