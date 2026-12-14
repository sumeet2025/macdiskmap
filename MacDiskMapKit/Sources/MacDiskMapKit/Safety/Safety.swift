import Foundation

/// How safe it is to delete something, from a fixed set of rules about where macOS, apps and
/// you keep things. A hint, not a guarantee.
public enum SafetyLevel: String, Codable, Sendable, CaseIterable, Comparable {
    /// Needed by macOS or holds data that's hard to get back (red).
    case protected
    /// Might be fine to delete, but look first (amber).
    case checkFirst
    /// Rebuilt or downloaded again when needed (green).
    case safe
    /// No rule covers it.
    case unknown

    public var title: String {
        switch self {
        case .protected: return "Protected"
        case .checkFirst: return "Check first"
        case .safe: return "Safe to clean"
        case .unknown: return "Unknown"
        }
    }

    /// Higher is riskier. Unknown sits between safe and check first.
    public var risk: Int {
        switch self {
        case .safe: return 0
        case .unknown: return 1
        case .checkFirst: return 2
        case .protected: return 3
        }
    }

    public static func < (lhs: SafetyLevel, rhs: SafetyLevel) -> Bool { lhs.risk < rhs.risk }
}

/// One rule. `pattern` is a path ("/System", "~/Library/Caches") whose components may use `*`
/// and `?`, or for `.name` rules a single file or folder name ("node_modules", "*.dmg").
public struct SafetyRule: Codable, Sendable, Hashable {
    public enum Scope: String, Codable, Sendable {
        /// Only the path itself.
        case exact
        /// The path and everything inside it.
        case tree
        /// Any item with this name, anywhere, and everything inside it.
        case name
    }

    public var pattern: String
    public var scope: Scope
    public var level: SafetyLevel
    /// One or two plain sentences shown to the user.
    public var why: String
    /// A locked rule wins over any more specific rule inside it, such as everything under /System.
    public var locked: Bool

    public init(_ pattern: String, _ scope: Scope, _ level: SafetyLevel, _ why: String, locked: Bool = false) {
        self.pattern = pattern
        self.scope = scope
        self.level = level
        self.why = why
        self.locked = locked
    }

    private enum CodingKeys: String, CodingKey { case pattern, scope, level, why, locked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pattern = try c.decode(String.self, forKey: .pattern)
        scope = try c.decode(Scope.self, forKey: .scope)
        level = try c.decode(SafetyLevel.self, forKey: .level)
        why = try c.decode(String.self, forKey: .why)
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
    }
}

/// The verdict for one path.
public struct SafetyVerdict: Sendable, Hashable {
    public var level: SafetyLevel
    public var why: String
    /// The rule that decided it, or nil for `.unknown`.
    public var rule: SafetyRule?

    public static let unknown = SafetyVerdict(level: .unknown, why: "MacDiskMap has no rule for this item. Check what it is before deleting it.", rule: nil)
}

/// Applies `SafetyRule`s to absolute paths. Thread-safe; results are cached.
public final class SafetyClassifier: @unchecked Sendable {
    public let rules: [SafetyRule]
    public let homeDirectory: String

    private struct Compiled {
        let rule: SafetyRule
        let components: [String] // expanded path components, or one name for `.name`
        let hasWildcard: Bool
    }

    private let compiled: [Compiled]
    private let lock = NSLock()
    private var cache: [String: SafetyVerdict] = [:]

    public init(rules: [SafetyRule] = SafetyRuleBook.standard, homeDirectory: String = NSHomeDirectory()) {
        self.rules = rules
        let home = SafetyClassifier.clean(homeDirectory)
        self.homeDirectory = home
        compiled = rules.map { rule in
            if rule.scope == .name {
                return Compiled(rule: rule, components: [rule.pattern], hasWildcard: SafetyClassifier.hasWildcard(rule.pattern))
            }
            var path = rule.pattern
            if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
            let parts = SafetyClassifier.components(SafetyClassifier.clean(path))
            return Compiled(rule: rule, components: parts, hasWildcard: parts.contains(where: SafetyClassifier.hasWildcard))
        }
    }

    /// Reads rules from JSON: an array of `{pattern, scope, level, why, locked?}`.
    public convenience init(json: Data, homeDirectory: String = NSHomeDirectory()) throws {
        let rules = try JSONDecoder().decode([SafetyRule].self, from: json)
        self.init(rules: rules, homeDirectory: homeDirectory)
    }

    /// The verdict for an absolute path. Among matching rules a locked one wins, then the one
    /// matching deepest in the path, then the riskier one.
    /// `remember: false` skips the cache, for one-off sweeps over many files.
    public func classify(_ path: String, remember: Bool = true) -> SafetyVerdict {
        let path = SafetyClassifier.clean(path)
        lock.lock()
        if let hit = cache[path] { lock.unlock(); return hit }
        lock.unlock()

        let parts = SafetyClassifier.components(path)
        var best: (rule: SafetyRule, depth: Int)?
        for entry in compiled {
            guard let depth = matchDepth(entry, parts) else { continue }
            if let current = best {
                if current.rule.locked && !entry.rule.locked { continue }
                if entry.rule.locked && !current.rule.locked { best = (entry.rule, depth); continue }
                if depth > current.depth || (depth == current.depth && entry.rule.level > current.rule.level) {
                    best = (entry.rule, depth)
                }
            } else {
                best = (entry.rule, depth)
            }
        }
        let verdict = best.map { SafetyVerdict(level: $0.rule.level, why: $0.rule.why, rule: $0.rule) } ?? .unknown
        guard remember else { return verdict }

        lock.lock()
        if cache.count > 50_000 { cache.removeAll(keepingCapacity: true) }
        cache[path] = verdict
        lock.unlock()
        return verdict
    }

    /// The verdict for deleting `path`, which also removes everything inside it: protected when
    /// a protected path (from a rule without wildcards) is inside it.
    public func classifyForDeletion(_ path: String) -> SafetyVerdict {
        let own = classify(path)
        if own.level == .protected { return own }
        let parts = SafetyClassifier.components(SafetyClassifier.clean(path))
        for entry in compiled where entry.rule.level == .protected && entry.rule.scope != .name && !entry.hasWildcard {
            if entry.components.count > parts.count, Array(entry.components.prefix(parts.count)) == parts {
                let inner = "/" + entry.components.joined(separator: "/")
                return SafetyVerdict(level: .protected,
                                     why: "It contains \(inner). \(entry.rule.why)",
                                     rule: entry.rule)
            }
        }
        return own
    }

    /// The deepest component index (1-based) at which `entry` matches, or nil.
    private func matchDepth(_ entry: Compiled, _ parts: [String]) -> Int? {
        switch entry.rule.scope {
        case .name:
            let pattern = entry.components[0]
            // The deepest component with this name decides, so "node_modules" inside "node_modules" counts once.
            for index in stride(from: parts.count - 1, through: 0, by: -1)
            where SafetyClassifier.glob(pattern, parts[index]) {
                return index + 1
            }
            return nil
        case .exact, .tree:
            let rule = entry.components
            if entry.rule.scope == .exact ? parts.count != rule.count : parts.count < rule.count { return nil }
            for (index, piece) in rule.enumerated() where !SafetyClassifier.glob(piece, parts[index]) {
                return nil
            }
            return rule.count
        }
    }

    // MARK: Helpers

    static func clean(_ path: String) -> String {
        var out = path
        while out.count > 1 && out.hasSuffix("/") { out.removeLast() }
        return out
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func hasWildcard(_ s: String) -> Bool { s.contains("*") || s.contains("?") }

    /// `*` matches any run of characters, `?` one character. Case-insensitive, like APFS by default.
    static func glob(_ pattern: String, _ text: String) -> Bool {
        if !hasWildcard(pattern) { return pattern.caseInsensitiveCompare(text) == .orderedSame }
        let p = Array(pattern.lowercased()), t = Array(text.lowercased())
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) {
                pi += 1; ti += 1
            } else if pi < p.count && p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
