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
        VStack(alignment: .leading, spacing: 8) {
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
            }
            Spacer(minLength: 0)
        }
        reclaimBar(estimate)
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


    /// The thick segmented bar with each category's size inside it.
    @ViewBuilder
    private func reclaimBar(_ estimate: ReclaimEstimate) -> some View {
        let segments = makeSegments(estimate)
        if let store = duplicateStore, store.isRunning {
            TimelineView(.periodic(from: store.startedAt ?? Date(), by: 1)) { context in
                ReclaimSegmentBar(segments: makeSegments(estimate, duplicatesElapsed: store.elapsed(at: context.date)))
            }
        } else {
            ReclaimSegmentBar(segments: segments)
        }
    }

    private func makeSegments(_ estimate: ReclaimEstimate, duplicatesElapsed: TimeInterval? = nil) -> [ReclaimSegment] {
        var segments: [ReclaimSegment] = []
        if let safeItems, !safeItems.isEmpty, estimate.safeBytes > 0 {
            let size = SizeFormatter.string(estimate.safeBytes)
            segments.append(ReclaimSegment(
                kind: .safe, bytes: estimate.safeBytes,
                labels: ["Safe to clean \(size)", "Safe \(size)", size],
                color: SafetyLevel.safe.color,
                help: "Safe to clean: \(size). Caches, logs, build folders and similar items the safety rules mark green. Click to see them.",
                enabled: true, dashed: false,
                action: { showingSafeItems = true }))
        }
        if let store = duplicateStore, store.isRunning {
            let elapsed = DuplicateTiming.elapsedString(duplicatesElapsed ?? 0)
            segments.append(ReclaimSegment(
                kind: .duplicates, bytes: 0,
                labels: ["Scanning duplicates… \(elapsed)", "Duplicates… \(elapsed)", elapsed],
                color: .purple,
                help: "Searching this scan for duplicate files. Click to open Duplicate Finder.",
                enabled: true, dashed: true,
                action: { model.showDuplicates() }))
        } else if let duplicates = estimate.duplicateBytes {
            if duplicates > 0 {
                let size = SizeFormatter.string(duplicates)
                segments.append(ReclaimSegment(
                    kind: .duplicates, bytes: duplicates,
                    labels: ["Duplicates \(size)", "Dupes \(size)", size],
                    color: .purple,
                    help: "Duplicates: \(size) in extra copies of identical files, keeping one of each. Click to open Duplicate Finder.",
                    enabled: true, dashed: false,
                    action: { model.showDuplicates() }))
            }
        } else {
            segments.append(ReclaimSegment(
                kind: .duplicates, bytes: 0,
                labels: ["Find duplicates", "Find"],
                color: .purple,
                help: "Search this scan for duplicate files",
                enabled: true, dashed: true,
                action: { model.showDuplicates() }))
        }
        if estimate.vaultBytes > 0 {
            let size = SizeFormatter.string(estimate.vaultBytes)
            segments.append(ReclaimSegment(
                kind: .vault, bytes: estimate.vaultBytes,
                labels: ["In the Vault \(size)", "Vault \(size)", size],
                color: .pink,
                help: "In the Vault: \(size). Things you deleted that are waiting in the Vault. Emptying it frees this space. Click to open the Vault.",
                enabled: true, dashed: false,
                action: { model.sidebarSelection = .vault }))
        }
        return segments
    }

    private var currentEstimate: ReclaimEstimate {
        let safe = safeItems ?? []
        var duplicates: Int64?
        if let store = model.duplicates(forSessionKey: AppModel.key(for: session.url)), store.hasResults {
            duplicates = ReclaimEstimator.duplicateBytes(store.report.groups, excludingUnder: safe.map(\.path))
        }
        let vaultBytes = ReclaimEstimator.vaultBytes(for: model.vault.items,
                                                     under: session.url.path,
                                                     homeVaultRoot: model.vault.vault.locator.homeVaultRoot)
        return ReclaimEstimate(safeBytes: safe.reduce(0) { $0 + $1.size },
                               duplicateBytes: duplicates,
                               vaultBytes: vaultBytes)
    }

    private func fraction(_ estimate: ReclaimEstimate) -> Double {
        let total = root.size(model.sizeMode)
        guard total > 0 else { return 0 }
        return min(1, Double(estimate.totalBytes) / Double(total))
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

/// One clickable part of the thick reclaim bar.
private struct ReclaimSegment: Identifiable {
    enum Kind { case safe, duplicates, vault }
    let kind: Kind
    let bytes: Int64
    /// Full, short and size-only labels, tried in that order as the segment gets narrower.
    let labels: [String]
    let color: Color
    let help: String
    let enabled: Bool
    let dashed: Bool
    let action: () -> Void

    var id: Int {
        switch kind {
        case .safe: return 0
        case .duplicates: return 1
        case .vault: return 2
        }
    }
}

/// A thick segmented bar: rounded only at the outer ends, flat where segments meet, with a
/// narrow gap between them. Each segment shows its category and size and can be clicked.
private struct ReclaimSegmentBar: View {
    let segments: [ReclaimSegment]

    private let height: CGFloat = 30
    private let gap: CGFloat = 2
    private let inset: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width - inset * 2)
            let widths = Self.widths(for: segments, in: width, gap: gap)
            HStack(spacing: gap) {
                ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                    ReclaimSegmentView(segment: segment)
                        .frame(width: widths[index])
                }
                if segments.isEmpty {
                    Spacer(minLength: 0)
                }
            }
            .frame(height: height - inset * 2)
            .clipShape(Capsule())
            .padding(inset)
            .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .frame(height: height)
    }

    /// Widths in proportion to bytes, but never below a minimum that fits a short label, so a
    /// small category such as a few hundred KB in the Vault stays readable and clickable.
    static func widths(for segments: [ReclaimSegment], in width: CGFloat, gap: CGFloat) -> [CGFloat] {
        guard !segments.isEmpty else { return [] }
        let available = max(0, width - gap * CGFloat(segments.count - 1))
        let minimum = min(CGFloat(96), available / CGFloat(segments.count))
        // "Find duplicates" has no size yet; give it the minimum.
        let weights = segments.map { max(0, Double($0.bytes)) }
        let totalWeight = weights.reduce(0, +)
        var result = [CGFloat](repeating: minimum, count: segments.count)
        let flexible = max(0, available - minimum * CGFloat(segments.count))
        for index in segments.indices {
            let share = totalWeight > 0 ? weights[index] / totalWeight : 1 / Double(segments.count)
            result[index] += flexible * CGFloat(share)
        }
        // Correct rounding so the segments fill the track exactly.
        let used = result.reduce(0, +)
        if let last = result.indices.last, used != available {
            result[last] += available - used
        }
        return result.map { max(0, $0) }
    }
}

private struct ReclaimSegmentView: View {
    let segment: ReclaimSegment
    @State private var hovering = false

    var body: some View {
        Button(action: segment.action) {
            ZStack {
                Rectangle()
                    .fill(segment.color)
                    .opacity(segment.dashed ? 0.35 : 1)
                if segment.dashed {
                    Rectangle()
                        .strokeBorder(segment.color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                }
                if hovering && segment.enabled {
                    Rectangle().fill(Color.white.opacity(0.16))
                }
                ViewThatFits(in: .horizontal) {
                    ForEach(segment.labels, id: \.self) { label in
                        Text(label)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                    }
                }
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(segment.dashed ? Color.primary : Color.white)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!segment.enabled)
        .onHover { hovering = $0 }
        .help(segment.help)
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
