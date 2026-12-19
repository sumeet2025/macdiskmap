import SwiftUI
import AppKit
import MacDiskMapKit

/// An sRGB colour saved as its components, because Color itself can't be stored safely.
struct SafetyRGB: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(_ color: Color) {
        let srgb = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        self.init(red: Double(srgb.redComponent), green: Double(srgb.greenComponent),
                  blue: Double(srgb.blueComponent), alpha: Double(srgb.alphaComponent))
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

/// What a safety badge shows: one of the level's SF Symbols, or a plain dot.
struct SafetyIconChoice: Identifiable, Hashable {
    /// nil draws a plain dot.
    let symbol: String?
    let name: String

    var id: String { symbol ?? SafetyAppearance.plainDotID }
}

extension SafetyLevel {
    /// The icons offered for this level in Settings. The first is the default.
    var iconChoices: [SafetyIconChoice] {
        let plain = SafetyIconChoice(symbol: nil, name: "Plain dot")
        switch self {
        case .protected:
            return [SafetyIconChoice(symbol: "hand.raised.fill", name: "Raised hand"),
                    SafetyIconChoice(symbol: "lock.fill", name: "Lock"),
                    SafetyIconChoice(symbol: "xmark.octagon.fill", name: "Stop sign"),
                    SafetyIconChoice(symbol: "nosign", name: "No entry"),
                    SafetyIconChoice(symbol: "shield.fill", name: "Shield"),
                    plain]
        case .checkFirst:
            return [SafetyIconChoice(symbol: "exclamationmark.circle.fill", name: "Exclamation mark"),
                    SafetyIconChoice(symbol: "exclamationmark.triangle.fill", name: "Warning triangle"),
                    SafetyIconChoice(symbol: "eye.fill", name: "Eye"),
                    SafetyIconChoice(symbol: "questionmark.circle.fill", name: "Question mark"),
                    SafetyIconChoice(symbol: "magnifyingglass", name: "Magnifying glass"),
                    plain]
        case .safe:
            return [SafetyIconChoice(symbol: "checkmark.circle.fill", name: "Checkmark"),
                    SafetyIconChoice(symbol: "checkmark.seal.fill", name: "Checkmark seal"),
                    SafetyIconChoice(symbol: "hand.thumbsup.fill", name: "Thumbs up"),
                    SafetyIconChoice(symbol: "trash.fill", name: "Trash"),
                    SafetyIconChoice(symbol: "leaf.fill", name: "Leaf"),
                    plain]
        case .unknown:
            return [SafetyIconChoice(symbol: "questionmark.circle", name: "Question mark")]
        }
    }

    /// The built-in colour, also used when no custom colour is saved.
    var defaultRGB: SafetyRGB {
        switch self {
        case .protected: return SafetyRGB(red: 0.86, green: 0.22, blue: 0.20)
        case .checkFirst: return SafetyRGB(red: 0.95, green: 0.62, blue: 0.10)
        case .safe: return SafetyRGB(red: 0.20, green: 0.68, blue: 0.33)
        case .unknown: return SafetyRGB(Color.secondary)
        }
    }

    var defaultSymbol: String? {
        switch self {
        case .protected: return "hand.raised.fill"
        case .checkFirst: return "exclamationmark.circle.fill"
        case .safe: return "checkmark.circle.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    /// Short key name for UserDefaults.
    var settingsKey: String {
        switch self {
        case .protected: return "protected"
        case .checkFirst: return "checkFirst"
        case .safe: return "safe"
        case .unknown: return "unknown"
        }
    }
}

/// The user's safety colours, icons and badge size, saved in UserDefaults and
/// shared so every badge, chip and key updates as soon as a setting changes.
final class SafetyAppearance: ObservableObject {
    static let shared = SafetyAppearance()

    static let plainDotID = "plain"
    static let defaultBadgeScale = 1.4
    static let badgeScaleRange: ClosedRange<Double> = 1.0...2.5

    static let configurableLevels: [SafetyLevel] = [.protected, .checkFirst, .safe]

    private static let keyPrefix = "MacDiskMap.safetyAppearance."
    private static let badgeScaleKey = keyPrefix + "badgeScale"

    @Published private(set) var colors: [SafetyLevel: SafetyRGB]
    /// The symbol name, or plainDotID for a plain dot.
    @Published private(set) var symbols: [SafetyLevel: String]
    @Published private(set) var badgeScale: Double

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var colors: [SafetyLevel: SafetyRGB] = [:]
        var symbols: [SafetyLevel: String] = [:]
        for level in SafetyAppearance.configurableLevels {
            if let data = defaults.data(forKey: SafetyAppearance.colorKey(level)),
               let saved = try? JSONDecoder().decode(SafetyRGB.self, from: data) {
                colors[level] = saved
            } else {
                colors[level] = level.defaultRGB
            }
            if let saved = defaults.string(forKey: SafetyAppearance.symbolKey(level)) {
                if saved == SafetyAppearance.plainDotID || level.iconChoices.contains(where: { $0.symbol == saved }) {
                    symbols[level] = saved
                } else {
                    symbols[level] = level.defaultSymbol ?? SafetyAppearance.plainDotID
                }
            } else {
                symbols[level] = level.defaultSymbol ?? SafetyAppearance.plainDotID
            }
        }
        self.colors = colors
        self.symbols = symbols
        let savedScale = defaults.object(forKey: SafetyAppearance.badgeScaleKey) as? Double
        self.badgeScale = SafetyAppearance.clampScale(savedScale ?? SafetyAppearance.defaultBadgeScale)
    }

    // MARK: Reading

    func color(for level: SafetyLevel) -> Color {
        guard level != .unknown else { return Color.secondary }
        return (colors[level] ?? level.defaultRGB).color
    }

    /// The chosen symbol, or nil for a plain dot.
    func symbol(for level: SafetyLevel) -> String? {
        guard level != .unknown else { return level.defaultSymbol }
        let chosen = symbols[level] ?? level.defaultSymbol
        return chosen == SafetyAppearance.plainDotID ? nil : chosen
    }

    /// A symbol that always exists, for Labels. A plain dot becomes a filled circle.
    func labelSymbol(for level: SafetyLevel) -> String {
        symbol(for: level) ?? "circle.fill"
    }

    /// Scales a badge from the size it was designed at.
    func scaled(_ size: CGFloat) -> CGFloat {
        size * CGFloat(badgeScale)
    }

    var isDefault: Bool {
        badgeScale == SafetyAppearance.defaultBadgeScale && SafetyAppearance.configurableLevels.allSatisfy {
            (colors[$0] ?? $0.defaultRGB) == $0.defaultRGB && symbol(for: $0) == $0.defaultSymbol
        }
    }

    // MARK: Changing

    func setColor(_ color: Color, for level: SafetyLevel) {
        guard level != .unknown else { return }
        let rgb = SafetyRGB(color)
        guard colors[level] != rgb else { return }
        colors[level] = rgb
        if let data = try? JSONEncoder().encode(rgb) {
            defaults.set(data, forKey: SafetyAppearance.colorKey(level))
        }
    }

    func setSymbol(_ symbol: String?, for level: SafetyLevel) {
        guard level != .unknown else { return }
        symbols[level] = symbol ?? SafetyAppearance.plainDotID
        defaults.set(symbol ?? SafetyAppearance.plainDotID, forKey: SafetyAppearance.symbolKey(level))
    }

    func setBadgeScale(_ scale: Double) {
        let clamped = SafetyAppearance.clampScale(scale)
        guard clamped != badgeScale else { return }
        badgeScale = clamped
        defaults.set(clamped, forKey: SafetyAppearance.badgeScaleKey)
    }

    func resetToDefaults() {
        for level in SafetyAppearance.configurableLevels {
            colors[level] = level.defaultRGB
            symbols[level] = level.defaultSymbol ?? SafetyAppearance.plainDotID
            defaults.removeObject(forKey: SafetyAppearance.colorKey(level))
            defaults.removeObject(forKey: SafetyAppearance.symbolKey(level))
        }
        badgeScale = SafetyAppearance.defaultBadgeScale
        defaults.removeObject(forKey: SafetyAppearance.badgeScaleKey)
    }

    // MARK: Bindings for Settings

    func colorBinding(for level: SafetyLevel) -> Binding<Color> {
        Binding(get: { self.color(for: level) },
                set: { self.setColor($0, for: level) })
    }

    func symbolBinding(for level: SafetyLevel) -> Binding<String> {
        Binding(get: { self.symbol(for: level) ?? SafetyAppearance.plainDotID },
                set: { self.setSymbol($0 == SafetyAppearance.plainDotID ? nil : $0, for: level) })
    }

    var badgeScaleBinding: Binding<Double> {
        Binding(get: { self.badgeScale },
                set: { self.setBadgeScale($0) })
    }

    // MARK: Helpers

    private static func clampScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return defaultBadgeScale }
        return min(max(scale, badgeScaleRange.lowerBound), badgeScaleRange.upperBound)
    }

    private static func colorKey(_ level: SafetyLevel) -> String { keyPrefix + level.settingsKey + ".color" }
    private static func symbolKey(_ level: SafetyLevel) -> String { keyPrefix + level.settingsKey + ".symbol" }
}
