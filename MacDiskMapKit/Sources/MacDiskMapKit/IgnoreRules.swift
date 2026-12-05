import Foundation

/// Name patterns skipped by Compare (and, optionally, by a disk scan).
///
/// Each pattern is matched against a file or folder's name only, case-insensitively.
/// `*` matches any run of characters, `?` matches one character. A short extension
/// shorthand such as `.log` is treated as `*.log`. Exact names like `.DS_Store` stay exact.
public struct IgnoreRules: Sendable, Hashable, Codable {
    public var isEnabled: Bool
    /// Raw patterns as the user entered them (or the defaults).
    public var patterns: [String]

    public init(isEnabled: Bool = true, patterns: [String] = IgnoreRules.defaultPatterns) {
        self.isEnabled = isEnabled
        self.patterns = patterns
    }

    public static let defaultPatterns: [String] = [
        ".DS_Store",
        "._*",
        ".Spotlight-V100",
        ".Trashes",
        ".fseventsd",
        ".TemporaryItems",
        ".DocumentRevisions-V100",
        "Thumbs.db",
        "desktop.ini",
        ".localized",
        "Icon\r",
    ]

    public static let macOSJunk: [String] = [
        ".DS_Store",
        "._*",
        ".Spotlight-V100",
        ".Trashes",
        ".fseventsd",
        ".TemporaryItems",
        ".DocumentRevisions-V100",
        ".localized",
        "Icon\r",
    ]

    public static let windowsJunk: [String] = [
        "Thumbs.db",
        "desktop.ini",
    ]

    public static let tempFiles: [String] = [
        "*.tmp",
        "*~",
        "*.part",
        "*.crdownload",
    ]

    public static let logs: [String] = [
        "*.log",
    ]

    public static var defaults: IgnoreRules { IgnoreRules(isEnabled: true, patterns: defaultPatterns) }
    public static var disabled: IgnoreRules { IgnoreRules(isEnabled: false, patterns: defaultPatterns) }

    /// True when `name` (a single path component) should be skipped.
    public func matches(_ name: String) -> Bool {
        guard isEnabled, !name.isEmpty else { return false }
        for raw in patterns {
            let trimmed = raw.trimmingCharacters(in: .whitespaces) // not newlines: the Icon file ends with a carriage return
            if trimmed.isEmpty { continue }
            if Self.glob(Self.normalized(trimmed), matches: name) { return true }
        }
        return false
    }

    /// Turns `.log` into `*.log` and interprets a typed `\\r` as a carriage return.
    public static func normalized(_ raw: String) -> String {
        var pattern = raw.trimmingCharacters(in: .whitespaces)
        pattern = pattern.replacingOccurrences(of: "\\r", with: "\r")
        if isExtensionShorthand(pattern) {
            return "*" + pattern
        }
        return pattern
    }

    /// `.log` / `.tmp` (a leading dot and 1...8 lowercase or digit characters) means `*.log`.
    /// Names such as `.DS_Store` or `.Trashes` stay exact.
    public static func isExtensionShorthand(_ pattern: String) -> Bool {
        guard pattern.hasPrefix("."), !pattern.contains(where: { $0 == "*" || $0 == "?" }) else { return false }
        let rest = pattern.dropFirst()
        guard (1...8).contains(rest.count) else { return false }
        return rest.allSatisfy { ch in
            guard ch.isASCII, ch.isLetter || ch.isNumber else { return false }
            return !ch.isUppercase
        }
    }

    /// How a stored pattern should appear in the list (`Icon\r` for the Mac Icon file).
    public static func displayString(_ pattern: String) -> String {
        pattern.replacingOccurrences(of: "\r", with: "\\r")
    }

    /// True when every pattern in `group` is already in `patterns`.
    public func contains(group: [String]) -> Bool {
        let have = Set(patterns.map { Self.normalized($0).lowercased() })
        return group.allSatisfy { have.contains(Self.normalized($0).lowercased()) }
    }

    public mutating func set(group: [String], included: Bool) {
        if included {
            for pattern in group where !contains(pattern: pattern) {
                patterns.append(pattern)
            }
        } else {
            let drop = Set(group.map { Self.normalized($0).lowercased() })
            patterns.removeAll { drop.contains(Self.normalized($0).lowercased()) }
        }
    }

    public func contains(pattern: String) -> Bool {
        let target = Self.normalized(pattern).lowercased()
        return patterns.contains { Self.normalized($0).lowercased() == target }
    }

    /// Case-insensitive glob: `*` any run of characters, `?` one character, otherwise exact.
    public static func glob(_ pattern: String, matches name: String) -> Bool {
        // Lowercase letter by letter. `String.lowercased()` can normalize a trailing
        // carriage return (the "Icon\r" Finder file) and would make that name miss.
        globChars(fold(pattern), matches: fold(name))
    }

    private static func fold(_ s: String) -> [Character] {
        var out: [Character] = []
        for ch in s {
            if ch.isLetter {
                out.append(contentsOf: String(ch).lowercased())
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func globChars(_ pattern: [Character], matches name: [Character]) -> Bool {
        var pi = 0, ni = 0
        var star = -1, starN = -1
        while ni < name.count {
            if pi < pattern.count && (pattern[pi] == name[ni] || pattern[pi] == "?") {
                pi += 1
                ni += 1
            } else if pi < pattern.count && pattern[pi] == "*" {
                star = pi
                starN = ni
                pi += 1
            } else if star != -1 {
                starN += 1
                pi = star + 1
                ni = starN
            } else {
                return false
            }
        }
        while pi < pattern.count && pattern[pi] == "*" { pi += 1 }
        return pi == pattern.count
    }
}
