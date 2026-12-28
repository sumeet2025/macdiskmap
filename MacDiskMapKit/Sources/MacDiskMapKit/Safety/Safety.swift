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

    private struct OrderedRule {
        let rule: SafetyRule
        let order: Int
    }

    private final class TrieNode {
        var children: [String: TrieNode] = [:]
        var exactRule: OrderedRule?
        var treeRule: OrderedRule?
    }

    private struct WildcardPathRule {
        let rule: SafetyRule
        let order: Int
        let components: [String]
        let componentPatterns: [[Character]?] // non-nil when that component has a wildcard
    }

    private struct SuffixNameRule {
        let suffix: String
        let rule: SafetyRule
        let order: Int
    }

    private struct GlobNameRule {
        let pattern: [Character]
        let rule: SafetyRule
        let order: Int
    }

    private struct ProtectedPath {
        let rule: SafetyRule
        let components: [String]
        let inner: String
    }

    private let trieRoot = TrieNode()
    private let wildcardPathRules: [WildcardPathRule]
    private let exactNameRules: [String: OrderedRule]
    private let extensionNameRules: [String: OrderedRule]
    private let suffixNameRules: [SuffixNameRule]
    private let globNameRules: [GlobNameRule]
    private let hasLockedNameRule: Bool
    private let protectedPaths: [ProtectedPath]

    private let lock = NSLock()
    private var cache: [String: SafetyVerdict] = [:]

    public init(rules: [SafetyRule] = SafetyRuleBook.standard, homeDirectory: String = NSHomeDirectory()) {
        self.rules = rules
        let home = SafetyClassifier.clean(homeDirectory)
        self.homeDirectory = home

        var wildcardPaths: [WildcardPathRule] = []
        var exactNames: [String: OrderedRule] = [:]
        var extNames: [String: OrderedRule] = [:]
        var suffixNames: [SuffixNameRule] = []
        var globNames: [GlobNameRule] = []
        var lockedName = false
        var protectedList: [ProtectedPath] = []

        for (order, rule) in rules.enumerated() {
            let candidate = OrderedRule(rule: rule, order: order)
            if rule.scope == .name {
                if rule.locked { lockedName = true }
                let lower = SafetyClassifier.fastLowercased(rule.pattern)
                if !SafetyClassifier.hasWildcard(lower) {
                    if let existing = exactNames[lower] {
                        if SafetyClassifier.isBetterSameDepth(candidate, than: existing) {
                            exactNames[lower] = candidate
                        }
                    } else {
                        exactNames[lower] = candidate
                    }
                } else if lower.hasPrefix("*") {
                    let rest = String(lower.dropFirst())
                    if !SafetyClassifier.hasWildcard(rest) {
                        if rest.hasPrefix("."), rest.count > 1, !rest.dropFirst().contains(".") {
                            let ext = String(rest.dropFirst())
                            if let existing = extNames[ext] {
                                if SafetyClassifier.isBetterSameDepth(candidate, than: existing) {
                                    extNames[ext] = candidate
                                }
                            } else {
                                extNames[ext] = candidate
                            }
                        } else {
                            suffixNames.append(SuffixNameRule(suffix: rest, rule: rule, order: order))
                        }
                    } else {
                        globNames.append(GlobNameRule(pattern: Array(lower), rule: rule, order: order))
                    }
                } else {
                    globNames.append(GlobNameRule(pattern: Array(lower), rule: rule, order: order))
                }
                continue
            }

            var path = rule.pattern
            if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
            let rawParts = SafetyClassifier.components(SafetyClassifier.clean(path))
            let lowerParts = rawParts.map(SafetyClassifier.fastLowercased)
            let hasWild = lowerParts.contains(where: SafetyClassifier.hasWildcard)

            if rule.level == .protected && !hasWild {
                protectedList.append(ProtectedPath(rule: rule,
                                                   components: lowerParts,
                                                   inner: "/" + rawParts.joined(separator: "/")))
            }

            if hasWild {
                let patterns = lowerParts.map { SafetyClassifier.hasWildcard($0) ? Array($0) : nil }
                wildcardPaths.append(WildcardPathRule(rule: rule, order: order, components: lowerParts, componentPatterns: patterns))
            } else {
                var node = trieRoot
                for part in lowerParts {
                    if let next = node.children[part] {
                        node = next
                    } else {
                        let next = TrieNode()
                        node.children[part] = next
                        node = next
                    }
                }
                if rule.scope == .exact {
                    if let existing = node.exactRule {
                        if SafetyClassifier.isBetterSameDepth(candidate, than: existing) {
                            node.exactRule = candidate
                        }
                    } else {
                        node.exactRule = candidate
                    }
                } else {
                    if let existing = node.treeRule {
                        if SafetyClassifier.isBetterSameDepth(candidate, than: existing) {
                            node.treeRule = candidate
                        }
                    } else {
                        node.treeRule = candidate
                    }
                }
            }
        }

        self.wildcardPathRules = wildcardPaths
        self.exactNameRules = exactNames
        self.extensionNameRules = extNames
        self.suffixNameRules = suffixNames
        self.globNameRules = globNames
        self.hasLockedNameRule = lockedName
        self.protectedPaths = protectedList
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
        let cleaned = SafetyClassifier.clean(path)
        if remember {
            lock.lock()
            if let hit = cache[cleaned] { lock.unlock(); return hit }
            lock.unlock()
        }

        let lower = SafetyClassifier.fastLowercased(cleaned)
        let parts = lower.split(separator: "/", omittingEmptySubsequences: true)

        var best: (rule: SafetyRule, depth: Int, order: Int)?
        @inline(__always)
        func consider(_ rule: SafetyRule, depth: Int, order: Int) {
            if let current = best {
                if current.rule.locked && !rule.locked { return }
                if rule.locked && !current.rule.locked {
                    best = (rule, depth, order)
                    return
                }
                if depth > current.depth
                    || (depth == current.depth && (rule.level > current.rule.level
                        || (rule.level == current.rule.level && order < current.order))) {
                    best = (rule, depth, order)
                }
            } else {
                best = (rule, depth, order)
            }
        }

        // 1. Non-wildcard .exact and .tree rules via prefix trie: O(depth).
        var node = trieRoot
        if let r = node.treeRule { consider(r.rule, depth: 0, order: r.order) }
        if parts.isEmpty, let r = node.exactRule { consider(r.rule, depth: 0, order: r.order) }
        for index in 0..<parts.count {
            guard let next = node.children[String(parts[index])] else { break }
            node = next
            let depth = index + 1
            if let r = node.treeRule { consider(r.rule, depth: depth, order: r.order) }
            if depth == parts.count, let r = node.exactRule { consider(r.rule, depth: depth, order: r.order) }
        }

        // 2. Wildcard .exact and .tree rules (e.g. /Volumes/*).
        for entry in wildcardPathRules {
            let count = entry.components.count
            if entry.rule.scope == .exact ? parts.count != count : parts.count < count { continue }
            var matched = true
            for index in 0..<count {
                if let pat = entry.componentPatterns[index] {
                    if !SafetyClassifier.globLowerChars(pat, parts[index]) { matched = false; break }
                } else if parts[index] != entry.components[index] {
                    matched = false; break
                }
            }
            if matched { consider(entry.rule, depth: count, order: entry.order) }
        }

        // 3. .name rules, walking deepest component first.
        if !parts.isEmpty && (!exactNameRules.isEmpty || !extensionNameRules.isEmpty || !suffixNameRules.isEmpty || !globNameRules.isEmpty) {
            for index in stride(from: parts.count - 1, through: 0, by: -1) {
                let depth = index + 1
                if let current = best {
                    if current.rule.locked && (current.depth > depth || !hasLockedNameRule) { break }
                    if !hasLockedNameRule && current.depth > depth { break }
                }
                let part = parts[index]
                if !exactNameRules.isEmpty, let hit = exactNameRules[String(part)] {
                    consider(hit.rule, depth: depth, order: hit.order)
                }
                if !extensionNameRules.isEmpty, let dot = part.utf8.lastIndex(of: 0x2E) {
                    let afterDot = part.utf8.index(after: dot)
                    if afterDot < part.utf8.endIndex {
                        let ext = String(part[afterDot...])
                        if let hit = extensionNameRules[ext] {
                            consider(hit.rule, depth: depth, order: hit.order)
                        }
                    }
                }
                if !suffixNameRules.isEmpty {
                    for entry in suffixNameRules where part.hasSuffix(entry.suffix) {
                        consider(entry.rule, depth: depth, order: entry.order)
                    }
                }
                if !globNameRules.isEmpty {
                    for entry in globNameRules where SafetyClassifier.globLowerChars(entry.pattern, part) {
                        consider(entry.rule, depth: depth, order: entry.order)
                    }
                }
            }
        }

        let verdict = best.map { SafetyVerdict(level: $0.rule.level, why: $0.rule.why, rule: $0.rule) } ?? .unknown
        guard remember else { return verdict }

        lock.lock()
        if cache.count > 50_000 { cache.removeAll(keepingCapacity: true) }
        cache[cleaned] = verdict
        lock.unlock()
        return verdict
    }

    /// The verdict for deleting `path`, which also removes everything inside it: protected when
    /// a protected path (from a rule without wildcards) is inside it.
    public func classifyForDeletion(_ path: String) -> SafetyVerdict {
        let own = classify(path)
        if own.level == .protected { return own }
        let parts = SafetyClassifier.components(SafetyClassifier.fastLowercased(SafetyClassifier.clean(path)))
        for entry in protectedPaths {
            if entry.components.count > parts.count, Array(entry.components.prefix(parts.count)) == parts {
                return SafetyVerdict(level: .protected,
                                     why: "It contains \(entry.inner). \(entry.rule.why)",
                                     rule: entry.rule)
            }
        }
        return own
    }

    // MARK: Helpers

    private static func isBetterSameDepth(_ candidate: OrderedRule, than current: OrderedRule) -> Bool {
        if current.rule.locked && !candidate.rule.locked { return false }
        if candidate.rule.locked && !current.rule.locked { return true }
        if candidate.rule.level != current.rule.level { return candidate.rule.level > current.rule.level }
        return candidate.order < current.order
    }

    static func clean(_ path: String) -> String {
        guard path.count > 1, path.utf8.last == 0x2F else { return path }
        var out = path
        while out.count > 1 && out.hasSuffix("/") { out.removeLast() }
        return out
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func fastLowercased(_ s: String) -> String {
        let utf8 = s.utf8
        var hasUpper = false
        for b in utf8 {
            if b >= 128 { return s.lowercased() }
            if b >= 65 && b <= 90 { hasUpper = true }
        }
        guard hasUpper else { return s }
        var bytes = Array(utf8)
        for i in bytes.indices {
            let b = bytes[i]
            if b >= 65 && b <= 90 { bytes[i] = b &+ 32 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func hasWildcard(_ s: String) -> Bool { s.contains("*") || s.contains("?") }

    /// `*` matches any run of characters, `?` one character. Case-insensitive, like APFS by default.
    static func glob(_ pattern: String, _ text: String) -> Bool {
        let p = fastLowercased(pattern)
        let t = fastLowercased(text)
        if !hasWildcard(p) { return p == t }
        return globLowerChars(Array(p), t[...])
    }

    private static func globLowerChars(_ p: [Character], _ text: Substring) -> Bool {
        let t = Array(text)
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
