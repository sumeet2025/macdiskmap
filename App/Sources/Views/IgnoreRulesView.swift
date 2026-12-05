import SwiftUI
import MacDiskMapKit

/// Ignore button and popover in the Compare toolbar.
struct IgnoreRulesButton: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession
    @State private var isOpen = false
    @State private var draft = ""

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            Label("Ignore", systemImage: session.options.ignore.isEnabled ? "eye.slash" : "eye")
        }
        .help("Choose file names and types Compare should skip, such as .DS_Store")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            popover
                .frame(width: 360)
                .padding(16)
        }
    }

    private var rules: IgnoreRules { session.options.ignore }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Ignore matching files", isOn: Binding(
                get: { rules.isEnabled },
                set: { var next = rules; next.isEnabled = $0; apply(next) }
            ))
            .toggleStyle(.switch)

            Text("Compare skips these names on both sides, so they don't count as differences and aren't copied with a folder. Patterns are case-insensitive. Use *.log or .log for an extension, or a name such as .DS_Store.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            groupToggle("macOS junk", group: IgnoreRules.macOSJunk)
            groupToggle("Windows junk", group: IgnoreRules.windowsJunk)
            groupToggle("Temp files (*.tmp, *~, *.part, *.crdownload)", group: IgnoreRules.tempFiles)
            groupToggle("Logs (*.log)", group: IgnoreRules.logs)

            HStack(spacing: 6) {
                TextField("Add a pattern, e.g. *.log or .DS_Store", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addDraft)
                Button("Add", action: addDraft)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            List {
                ForEach(Array(rules.patterns.enumerated()), id: \.offset) { index, pattern in
                    HStack {
                        Text(IgnoreRules.displayString(pattern))
                            .font(.system(.body, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            var next = rules
                            guard rules.patterns.indices.contains(index) else { return }
                            next.patterns.remove(at: index)
                            apply(next)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 160)
            .listStyle(.inset)

            Toggle("Ignore in scans too", isOn: Binding(
                get: { IgnorePreferences.ignoreInScans },
                set: { IgnorePreferences.ignoreInScans = $0 }
            ))
            .help("Also omit matching names from the main file tree and treemap on the next scan. Off by default, because a scan is often used to find leftover junk.")

            HStack {
                Button("Reset to defaults") {
                    apply(.defaults)
                }
                Spacer()
            }
        }
    }

    private func groupToggle(_ title: String, group: [String]) -> some View {
        Toggle(title, isOn: Binding(
            get: { rules.contains(group: group) },
            set: { on in
                var next = rules
                next.set(group: group, included: on)
                apply(next)
            }
        ))
        .toggleStyle(.checkbox)
        .disabled(!rules.isEnabled)
    }

    private func addDraft() {
        let raw = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        var next = rules
        if !next.contains(pattern: raw) {
            next.patterns.append(raw)
        }
        draft = ""
        apply(next)
    }

    private func apply(_ rules: IgnoreRules) {
        session.applyIgnore(rules)
        if session.left != nil, session.right != nil, !session.isRunning, !session.transferRunning {
            model.runComparison(session)
        }
    }
}
