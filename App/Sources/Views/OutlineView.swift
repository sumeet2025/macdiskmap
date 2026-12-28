import SwiftUI
import MacDiskMapKit

/// Sortable, hierarchical outline of the scanned tree.
struct OutlineView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: ScanSession
    let root: FileNode

    var body: some View {
        // With a cleanup filter on, the rows are the visible items only; otherwise the scan itself.
        Table(rows, children: \.children, selection: deferredBinding($session.selectedIDs), sortOrder: tableSortOrder) {
            TableColumn("Name", value: \.name) { row in
                NameCell(node: row.node)
            }
            .width(min: 180, ideal: 280)

            TableColumn(model.sizeMode.title, sortUsing: sizeComparator) { row in
                Text(SizeFormatter.string(row.node.size(model.sizeMode)))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 100)

            TableColumn("% of Parent", sortUsing: sizeComparator) { row in
                PercentCell(fraction: row.node.parent == nil ? nil : row.node.fractionOfParent(model.sizeMode))
            }
            .width(min: 120, ideal: 140)

            TableColumn("Items", value: \.itemCount) { row in
                Text(row.node.isDirectory ? row.node.itemCount.formatted() : "")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 50, ideal: 70)

            TableColumn("Modified", value: \.modificationSortDate) { row in
                Text(row.node.modificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 110, ideal: 150)
        }
        .id("\(session.treeRevision)-\(model.sizeMode.rawValue)-\(filterRevision)") // refresh on re-sort or size-mode change so the column header matches the toggle
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let node = root.node(withID: id) {
                NodeContextMenu(node: node, selectedIDs: ids)
            }
        } primaryAction: { ids in
            // Double-click: focus a folder in the treemap.
            if let id = ids.first, let node = root.node(withID: id), node.isDirectory {
                model.setFocus(node)
            }
        }
        .onDeleteCommand {
            model.beginBrowseDeletion()
        }
        .onKeyPress(.space) {
            guard model.canQuickLook || QuickLookController.shared.isShowing else { return .ignored }
            model.toggleQuickLook()
            return .handled
        }
    }

    private var rows: [OutlineRow] {
        [OutlineRow(node: root, filter: session.activeCleanupFilter)]
    }

    /// Changes when the filter result changes, so the table rebuilds its rows.
    private var filterRevision: String {
        guard let filter = session.activeCleanupFilter else { return "all" }
        return "\(filter.filter)-\(filter.visibleIDs.count)-\(filter.matchCount)"
    }

    /// Keeps the header arrow in sync with `model.sort` and the Size on Disk / File Size toggle.
    private var tableSortOrder: Binding<[KeyPathComparator<OutlineRow>]> {
        Binding(
            get: { Self.comparators(for: model.sort, sizeMode: model.sizeMode) },
            set: { newValue in
                guard let first = newValue.first else { return }
                let sort = Self.nodeSort(from: first)
                Task { @MainActor in
                    model.sort = sort
                }
            }
        )
    }


    private var sizeComparator: KeyPathComparator<OutlineRow> {
        model.sizeMode == .allocated
            ? KeyPathComparator(\OutlineRow.allocatedSize)
            : KeyPathComparator(\OutlineRow.logicalSize)
    }

    static func nodeSort(from comparator: KeyPathComparator<OutlineRow>) -> FileNodeSort {
        let ascending = comparator.order == .forward
        let field: FileNodeSortField
        if comparator.keyPath == \OutlineRow.name {
            field = .name
        } else if comparator.keyPath == \OutlineRow.itemCount {
            field = .itemCount
        } else if comparator.keyPath == \OutlineRow.modificationSortDate {
            field = .modificationDate
        } else {
            field = .size
        }
        return FileNodeSort(field: field, ascending: ascending)
    }

    static func comparators(for sort: FileNodeSort, sizeMode: SizeMode) -> [KeyPathComparator<OutlineRow>] {
        let order: SortOrder = sort.ascending ? .forward : .reverse
        switch sort.field {
        case .name:
            return [KeyPathComparator(\OutlineRow.name, order: order)]
        case .itemCount:
            return [KeyPathComparator(\OutlineRow.itemCount, order: order)]
        case .modificationDate:
            return [KeyPathComparator(\OutlineRow.modificationSortDate, order: order)]
        case .size:
            if sizeMode == .allocated {
                return [KeyPathComparator(\OutlineRow.allocatedSize, order: order)]
            }
            return [KeyPathComparator(\OutlineRow.logicalSize, order: order)]
        }
    }
}

extension FileNode {
    /// Non-optional date so the Modified column can be sorted.
    var modificationSortDate: Date { modificationDate ?? .distantPast }
}

struct NameCell: View {
    let node: FileNode
    @Environment(\.safetyClassifier) private var safety

    var body: some View {
        let verdict = safety?.classify(node.url.path)
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(node.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 16)
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if !node.isReadable {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.orange)
                    .help("Couldn't be read. Grant Full Disk Access to include it.")
            }
            if node.isSkippedMountPoint {
                Image(systemName: "externaldrive.badge.xmark")
                    .foregroundStyle(.secondary)
                    .help("Another mounted volume. Not scanned; scan it from the sidebar.")
            }
            if node.isSkippedFirmlinkTwin {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                    .help("Already counted through its normal location (APFS firmlink).")
            }
            if node.isDuplicateHardLink {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                    .help("Hard link to a file already counted in this scan.")
            }
            // The safety badge sits at the far right of the Name cell, after the name and
            // any lock, mount point or link icons, so it never covers the file or folder icon.
            if let verdict, verdict.level != .unknown {
                Spacer(minLength: 6)
                SafetyDot(verdict: verdict, size: 11, followsBadgeSize: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(tooltip(verdict))
    }

    private func tooltip(_ verdict: SafetyVerdict?) -> String {
        guard let verdict, verdict.level != .unknown else { return node.url.path }
        return "\(node.url.path)\n\(verdict.level.title): \(verdict.why)"
    }

    private var symbol: String {
        switch node.kind {
        case .directory: return node.parent == nil ? "internaldrive" : "folder.fill"
        case .file: return "doc"
        case .symbolicLink: return "arrow.triangle.turn.up.right.diamond"
        case .other: return "questionmark.square.dashed"
        }
    }
}

struct PercentCell: View {
    let fraction: Double?

    var body: some View {
        HStack(spacing: 6) {
            if let fraction {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.secondary.opacity(0.15))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.7))
                            .frame(width: geo.size.width * CGFloat(min(1, max(0, fraction))))
                    }
                }
                .frame(height: 8)
                Text(SizeFormatter.percent(fraction))
                    .monospacedDigit()
                    .font(.caption)
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }
}

struct NodeContextMenu: View {
    @EnvironmentObject private var model: AppModel
    let node: FileNode
    var selectedIDs: Set<String> = []

    var body: some View {
        if node.isDirectory {
            Button("Show in Treemap") { model.setFocus(node) }
        }
        if model.isMacFolder(node) {
            Divider()
            Button("Compare This Folder…") { model.compareFolder(node.url) }
            Button("Find Duplicates in This Folder") { model.findDuplicates(in: node) }
            Button("Scan This Folder") { model.scanFolder(node.url) }
            Divider()
        }
        if model.canRevealInFinder(node) {
            Button("Quick Look") { model.quickLook(node, selectedIDs: selectedIDs) }
            Button("Reveal in Finder") { model.revealInFinder(node) }
        }
        Button("Copy Path") { model.copyPath(node) }
        if !model.isShowingIOS {
            Divider()
            Button(model.isShowingPhone ? "Delete from Phone…" : "Delete…") {
                if !selectedIDs.isEmpty, let session = model.currentSession {
                    session.selectedIDs = selectedIDs
                } else if let session = model.currentSession, session.selectedIDs.isEmpty {
                    session.selectedIDs = [node.id]
                }
                model.beginBrowseDeletion()
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }
}

/// One row of the outline. Wraps a scanned item so a cleanup filter can hide rows without
/// changing the scan. Row IDs are the item IDs, so selection works as before.
struct OutlineRow: Identifiable {
    let node: FileNode
    let filter: CleanupFilterResult?

    var id: String { node.id }
    var name: String { node.name }
    var itemCount: Int { node.itemCount }
    var modificationSortDate: Date { node.modificationSortDate }
    var allocatedSize: Int64 { node.allocatedSize }
    var logicalSize: Int64 { node.logicalSize }

    /// Children for SwiftUI's hierarchical `Table`: `nil` marks a leaf row (no disclosure triangle).
    var children: [OutlineRow]? {
        guard node.isDirectory, !node.children.isEmpty else { return nil }
        let visible = filter?.visibleChildren(of: node) ?? node.children
        guard !visible.isEmpty else { return nil }
        return visible.map { OutlineRow(node: $0, filter: filter) }
    }
}
