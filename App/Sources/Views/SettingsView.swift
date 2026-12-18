import SwiftUI
import MacDiskMapKit

/// MacDiskMap › Settings… (⌘,): safety colours, icons and badge size.
struct SettingsView: View {
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        Form {
            Section {
                ForEach(SafetyAppearance.configurableLevels, id: \.self) { level in
                    SafetyLevelSettingsRow(level: level, appearance: appearance)
                }
            } header: {
                Text("Safety Colours and Icons")
            } footer: {
                Text("Colours and icons show straight away in the tree, the treemap, the legend and the delete sheet. The badge size changes the treemap; badges in the tree and other lists keep a fixed size.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Badge Size") {
                HStack(spacing: 10) {
                    Text("Small")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: appearance.badgeScaleBinding,
                           in: SafetyAppearance.badgeScaleRange,
                           step: 0.1)
                        .accessibilityLabel("Badge size")
                    Text("Large")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(Int((appearance.badgeScale * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                HStack(spacing: 16) {
                    Text("Preview")
                        .foregroundStyle(.secondary)
                    ForEach(SafetyAppearance.configurableLevels, id: \.self) { level in
                        HStack(spacing: 5) {
                            SafetyBadge(level: level, size: 13)
                            Text(level.title)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            HStack {
                Spacer()
                Button("Reset to Defaults") {
                    appearance.resetToDefaults()
                }
                .disabled(appearance.isDefault)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One level: its badge, a colour picker and a choice of icons.
private struct SafetyLevelSettingsRow: View {
    let level: SafetyLevel
    @ObservedObject var appearance: SafetyAppearance

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SafetyBadge(level: level, size: 13)
                .frame(width: 34, height: 34)
            Text(level.title)
                .frame(width: 100, alignment: .leading)
            ColorPicker("Colour", selection: appearance.colorBinding(for: level), supportsOpacity: false)
                .labelsHidden()
                .help("Colour for \(level.title)")
            Spacer()
            Picker("Icon", selection: appearance.symbolBinding(for: level)) {
                ForEach(level.iconChoices) { choice in
                    Label {
                        Text(choice.name)
                    } icon: {
                        if let symbol = choice.symbol {
                            Image(systemName: symbol)
                        } else {
                            Image(systemName: "circle.fill")
                        }
                    }
                    .tag(choice.id)
                }
            }
            .labelsHidden()
            .frame(width: 190)
            .help("Icon for \(level.title)")
        }
        .padding(.vertical, 2)
    }
}
