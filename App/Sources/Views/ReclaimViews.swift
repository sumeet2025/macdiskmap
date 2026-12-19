import SwiftUI
import AppKit
import MacDiskMapKit

/// "About X GB you can reclaim" for the current Mac scan: green items, extra duplicate copies,
/// and the Vault. Each part opens where you can act on it.
struct ReclaimCard: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var appearance = SafetyAppearance.shared
    @ObservedObject var session: ScanSession
    let root: FileNode

    /// Safe-to-clean items worked out by this card when the session has no matching cache yet.
    @State private var localSafeItems: [ReclaimItem]?
    @State private var localSafeItemsKey: String?

    /// The cached result for this scan if it matches, otherwise what this card worked out.
    private var safeItems: [ReclaimItem]? {
        if let cached = session.cachedSafeItems(sizeMode: model.sizeMode) { return cached }
        if localSafeItemsKey == session.safeItemsCacheKey(sizeMode: model.sizeMode) { return localSafeItems }
        return nil
    }
    @State private var showingSafeItems = false
    /// When the current safe-to-clean check started, for the elapsed timer.
    @State private var safeItemsStartedAt = Date()

    private var duplicateStore: DuplicatesStore? {
        model.duplicates(forSessionKey: AppModel.key(for: session.url))
    }

    var body: some View {
        let estimate = currentEstimate
        HStack(spacing: 14) {
            ReclaimRing(fraction: fraction(estimate))
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if safeItems == nil {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Working out what you can reclaim…")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                            TimelineView(.periodic(from: safeItemsStartedAt, by: 1)) { context in
                                let elapsed = context.date.timeIntervalSince(safeItemsStartedAt)
                                if elapsed > 1 {
                                    Text(DuplicateTiming.elapsedString(elapsed))
                                        .font(.callout)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Text("About \(SizeFormatter.string(estimate.totalBytes)) you can reclaim")
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    }
                    Text("Estimate")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .help("A rough guide: green items from the safety rules, extra copies of duplicate files, and what's in the Vault. Some apps rebuild caches, and you decide what to delete.")
                }
                HStack(spacing: 10) {
                    ReclaimLine(color: SafetyLevel.safe.color, title: "Safe to clean",
                                value: safeItems == nil ? "…" : SizeFormatter.string(estimate.safeBytes)) {
                        showingSafeItems = true
                    }
                    .disabled(safeItems?.isEmpty ?? true)
                    .help("Caches, logs, build folders and similar items the safety rules mark green")

                    Text("|")
                        .font(.callout)
                        .foregroundStyle(.tertiary)

                    if let store = duplicateStore, store.isRunning {
                        TimelineView(.periodic(from: store.startedAt ?? Date(), by: 1)) { context in
                            ReclaimLine(color: .purple, title: "Duplicates",
                                        value: "Searching… \(DuplicateTiming.elapsedString(store.elapsed(at: context.date)))") {
                                model.showDuplicates()
                            }
                            .help("Searching this scan for duplicate files")
                        }
                    } else {
                        ReclaimLine(color: .purple, title: "Duplicates",
                                    value: estimate.duplicateBytes.map(SizeFormatter.string) ?? "Find") {
                            model.showDuplicates()
                        }
                        .help(estimate.duplicateBytes == nil ? "Search this scan for duplicate files" : "Extra copies of identical files, keeping one of each")
                    }

                    Text("|")
                        .font(.callout)
                        .foregroundStyle(.tertiary)

                    ReclaimLine(color: .accentColor, title: "In the Vault",
                                value: SizeFormatter.string(estimate.vaultBytes)) {
                        model.sidebarSelection = .vault
                    }
                    .help("Things you deleted that are waiting in the Vault. Emptying it frees this space.")
                }
            }
            Spacer(minLength: 0)
            ReclaimBar(estimate: estimate)
                .frame(width: 160, height: 8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
        .task(id: "\(session.url.path)|\(session.treeRevision)|\(model.sizeMode.rawValue)") {
            let session = self.session
            let mode = model.sizeMode
            let key = session.safeItemsCacheKey(sizeMode: mode)
            if session.cachedSafeItems(sizeMode: mode) != nil { return }
            if session.safeItemsInProgress == key {
                // Another card already started this check; show its result when it arrives.
                return
            }
            localSafeItems = nil
            localSafeItemsKey = nil
            safeItemsStartedAt = Date()
            session.safeItemsInProgress = key
            let classifier = model.safety
            let root = self.root
            let revision = session.treeRevision
            // Runs to the end even if the user switches to another drive meanwhile, so the
            // result is ready when they come back. The result is stored on the session that
            // started it, and only if that scan hasn't changed since.
            let items = await Task.detached(priority: .userInitiated) {
                ReclaimEstimator.safeItems(in: root, classifier: classifier, mode: mode)
            }.value
            if session.safeItemsInProgress == key { session.safeItemsInProgress = nil }
            guard let items, session.treeRevision == revision else { return }
            session.cachedSafeItems = items
            session.cachedSafeItemsRevision = revision
            session.cachedSafeItemsSizeMode = mode
            localSafeItems = items
            localSafeItemsKey = key
        }
        .sheet(isPresented: $showingSafeItems) {
            SafeToCleanSheet(items: safeItems ?? [], root: root, mode: model.sizeMode)
        }
    }

    private var currentEstimate: ReclaimEstimate {
        let safe = safeItems ?? []
        var duplicates: Int64?
        if let store = model.duplicates(forSessionKey: AppModel.key(for: session.url)), store.hasResults {
            duplicates = ReclaimEstimator.duplicateBytes(store.report.groups, excludingUnder: safe.map(\.path))
        }
        return ReclaimEstimate(safeBytes: safe.reduce(0) { $0 + $1.size },
                               duplicateBytes: duplicates,
                               vaultBytes: model.vault.totalBytes)
    }

    private func fraction(_ estimate: ReclaimEstimate) -> Double {
        let total = root.size(model.sizeMode)
        guard total > 0 else { return 0 }
        return min(1, Double(estimate.totalBytes) / Double(total))
    }
}

private struct ReclaimLine: View {
    let color: Color
    let title: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .foregroundStyle(.secondary)
                Text(value)
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// How much of the scan could be reclaimed.
private struct ReclaimRing: View {
    let fraction: Double
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 5)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(SafetyLevel.safe.color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(fraction > 0 && fraction < 0.01 ? "<1%" : "\(Int((fraction * 100).rounded()))%")
                .font(.system(size: 9, weight: .semibold))
                .monospacedDigit()
        }
        .help("Share of this scan you could reclaim")
    }
}

/// The three parts side by side.
private struct ReclaimBar: View {
    let estimate: ReclaimEstimate
    @ObservedObject private var appearance = SafetyAppearance.shared

    var body: some View {
        GeometryReader { geo in
            let total = max(1, Double(estimate.totalBytes))
            HStack(spacing: 1) {
                segment(estimate.safeBytes, total, SafetyLevel.safe.color, geo.size.width)
                segment(estimate.duplicateBytes ?? 0, total, .purple, geo.size.width)
                segment(estimate.vaultBytes, total, .accentColor, geo.size.width)
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.15))
            .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private func segment(_ bytes: Int64, _ total: Double, _ color: Color, _ width: CGFloat) -> some View {
        if bytes > 0 {
            Rectangle()
                .fill(color)
                .frame(width: max(2, width * CGFloat(Double(bytes) / total)))
        }
    }
}

/// The biggest green items, with why each is safe, and a way to find them in the tree.
struct SafeToCleanSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let items: [ReclaimItem]
    let root: FileNode
    let mode: SizeMode

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Safe to clean")
                        .font(.title3.weight(.semibold))
                    Text("\(items.count.formatted()) \(items.count == 1 ? "item" : "items") · \(SizeFormatter.string(items.reduce(0) { $0 + $1.size }))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                SafetyChip(level: .safe)
            }
            Text("These are rebuilt or downloaded again when needed. Look through them, then select them in the tree and delete them into the Vault.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(items.prefix(200)) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .lineLimit(1)
                        Text(item.why)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .help(item.path)
                    Spacer()
                    Text(SizeFormatter.string(item.size))
                        .monospacedDigit()
                    Button("Show") { show([item]) }
                        .buttonStyle(.borderless)
                        .help("Select it in the tree")
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .help("Reveal in Finder")
                }
            }
            .frame(minHeight: 280)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Select All in Tree") { show(items) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(items.isEmpty)
                    .help("Select these items in the tree so you can delete them with ⌘⌫")
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
    }

    private func show(_ chosen: [ReclaimItem]) {
        guard let session = model.currentSession else { return }
        let ids = chosen.map(\.path).filter { root.node(withID: $0) != nil }
        if chosen.count == 1, let node = root.node(withID: chosen[0].path), let parent = node.parent {
            model.setFocus(parent)
        }
        session.selectedIDs = Set(ids)
        dismiss()
    }
}
