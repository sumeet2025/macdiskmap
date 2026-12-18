import SwiftUI
import MacDiskMapKit

extension SafetyLevel {
    /// The level's colour, or the colour chosen in Settings.
    var color: Color {
        SafetyAppearance.shared.color(for: self)
    }

    /// The level's symbol, or the one chosen in Settings. nil means a plain dot.
    var symbol: String? {
        SafetyAppearance.shared.symbol(for: self)
    }

    /// A symbol for Labels, where a plain dot is shown as a filled circle.
    var labelSymbol: String {
        SafetyAppearance.shared.labelSymbol(for: self)
    }
}

private struct SafetyClassifierKey: EnvironmentKey {
    static let defaultValue: SafetyClassifier? = nil
}

extension EnvironmentValues {
    /// Set for local scans when safety colours are on; nil hides the dots.
    var safetyClassifier: SafetyClassifier? {
        get { self[SafetyClassifierKey.self] }
        set { self[SafetyClassifierKey.self] = newValue }
    }
}

/// The level's symbol on a small light badge with a dark rim, so it stays readable
/// on the magenta, orange and red treemap tiles, and the shape tells the levels
/// apart even when the colours look alike.
struct SafetyBadge: View {
    let level: SafetyLevel
    /// The size at the old design scale. The badge size setting scales it.
    var size: CGFloat = 12
    /// Upper limit in points, used on small treemap tiles so the badge doesn't cover the name.
    var maxSize: CGFloat? = nil
    /// False in row lists such as the tree, which keep the badge at its default size
    /// so a large badge size doesn't make the rows taller or crowd the names.
    var followsBadgeSize: Bool = true
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        let scaled = followsBadgeSize
            ? appearance.scaled(size)
            : size * CGFloat(SafetyAppearance.defaultBadgeScale)
        let side = maxSize.map { max(size, min(scaled, $0)) } ?? scaled
        ZStack {
            Circle()
                .fill(Color.white)
            if let symbol = level.symbol {
                Image(systemName: symbol)
                    .font(.system(size: side * 0.66, weight: .bold))
                    .foregroundStyle(level.color)
            } else {
                Circle()
                    .fill(level.color)
                    .padding(side * 0.24)
            }
            Circle()
                .strokeBorder(Color.black.opacity(0.6), lineWidth: max(1, side * 0.08))
        }
        .frame(width: side, height: side)
    }
}

/// A small safety badge. Unknown items get no badge.
struct SafetyDot: View {
    let verdict: SafetyVerdict
    var size: CGFloat = 8
    var maxSize: CGFloat? = nil
    /// False to keep the default size whatever the badge size setting is.
    var followsBadgeSize: Bool = true

    var body: some View {
        if verdict.level != .unknown {
            SafetyBadge(level: verdict.level, size: size, maxSize: maxSize, followsBadgeSize: followsBadgeSize)
                .help("\(verdict.level.title): \(verdict.why)")
                .accessibilityLabel(verdict.level.title)
        }
    }
}

/// A coloured label such as "Safe to clean", for places with room to explain.
struct SafetyChip: View {
    let level: SafetyLevel
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        Label(level.title, systemImage: level.labelSymbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(level == .unknown ? Color.secondary : level.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(level.color.opacity(0.12), in: Capsule())
            .fixedSize()
    }
}

/// What the colours mean, shown under the treemap.
struct SafetyLegend: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        HStack(spacing: 12) {
            ForEach([SafetyLevel.protected, .checkFirst, .safe], id: \.self) { level in
                HStack(spacing: 4) {
                    SafetyBadge(level: level, size: 12)
                    Text(level.title)
                }
            }
            HStack(spacing: 4) {
                // Grows with the badge size setting, like the legend badges beside it.
                Circle().strokeBorder(Color.secondary, lineWidth: max(1, appearance.scaled(8) * 0.12))
                    .frame(width: appearance.scaled(8), height: appearance.scaled(8))
                Text("No rule")
            }
            Spacer()
            SettingsLink {
                Text("Customise…")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .font(.callout)
            .help("Change the safety colours, icons and badge size")
            Button("Hide") { model.showsSafetyColours = false }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .font(.callout)
                .help("Turn safety colours back on from the View menu")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .help("Colours are a guide from built-in rules about where macOS, apps and you keep things. Hover an item to see why. Red items are needed by macOS or hold data that's hard to get back.")
    }
}

/// Lists risky items in the delete sheet, with the reason for each.
struct DeletionSafetySummary: View {
    let risky: [(name: String, verdict: SafetyVerdict)]
    @Binding var acknowledged: Bool
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        let protected = risky.filter { $0.verdict.level == .protected }
        let check = risky.filter { $0.verdict.level == .checkFirst }
        VStack(alignment: .leading, spacing: 8) {
            if !protected.isEmpty {
                box(level: .protected,
                    title: protected.count == 1 ? "1 item is protected" : "\(protected.count.formatted()) items are protected",
                    rows: protected) {
                    Toggle("I understand this can break macOS or an app, or lose data that's hard to get back", isOn: $acknowledged)
                        .toggleStyle(.checkbox)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !check.isEmpty {
                box(level: .checkFirst,
                    title: check.count == 1 ? "1 item is worth a look first" : "\(check.count.formatted()) items are worth a look first",
                    rows: check) { EmptyView() }
            }
        }
    }

    private func box<Footer: View>(level: SafetyLevel, title: String, rows: [(name: String, verdict: SafetyVerdict)],
                                   @ViewBuilder footer: () -> Footer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: level.labelSymbol)
                .fontWeight(.semibold)
                .foregroundStyle(level.color)
            ForEach(Array(rows.prefix(4).enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(row.verdict.why)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if rows.count > 4 {
                Text("and \((rows.count - 4).formatted()) more")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            footer()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(level.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(level.color.opacity(0.35)))
    }
}
