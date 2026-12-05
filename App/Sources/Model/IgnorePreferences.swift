import Foundation
import MacDiskMapKit

/// Persisted ignore list and related Compare / scan switches.
enum IgnorePreferences {
    private static let enabledKey = "MacDiskMap.ignoreEnabled"
    private static let patternsKey = "MacDiskMap.ignorePatterns"
    private static let inScansKey = "MacDiskMap.ignoreInScans"
    private static let showIgnoredKey = "MacDiskMap.compareShowIgnored"

    static func load() -> IgnoreRules {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        let patterns: [String]
        if let saved = defaults.stringArray(forKey: patternsKey) {
            patterns = saved
        } else {
            patterns = IgnoreRules.defaultPatterns
        }
        return IgnoreRules(isEnabled: enabled, patterns: patterns)
    }

    static func save(_ rules: IgnoreRules) {
        let defaults = UserDefaults.standard
        defaults.set(rules.isEnabled, forKey: enabledKey)
        defaults.set(rules.patterns, forKey: patternsKey)
    }

    static var ignoreInScans: Bool {
        get { UserDefaults.standard.bool(forKey: inScansKey) }
        set { UserDefaults.standard.set(newValue, forKey: inScansKey) }
    }

    static var showIgnored: Bool {
        get { UserDefaults.standard.bool(forKey: showIgnoredKey) }
        set { UserDefaults.standard.set(newValue, forKey: showIgnoredKey) }
    }

    /// Scan options with the saved ignore list applied only when "Ignore in scans too" is on.
    static func scanOptions() -> ScanOptions {
        var options = ScanOptions()
        if ignoreInScans {
            options.ignore = load()
        }
        return options
    }
}
