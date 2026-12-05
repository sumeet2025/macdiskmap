import Foundation
import SwiftUI
import MacDiskMapKit

enum ComparePhase: Equatable {
    case idle
    case comparing
    case finished
    case cancelled
    case failed(String)
}

/// What a running comparison is doing.
enum CompareStage: Equatable {
    /// Reading the two sides (or picking up scans already made).
    case scanning
    case comparing
}

enum PaneSide: Hashable, Sendable {
    case left
    case right

    var other: PaneSide { self == .left ? .right : .left }
    var title: String { self == .left ? "Left" : "Right" }
}

/// One side of a comparison: a folder or drive on the Mac, or one storage of a connected phone.
enum CompareEndpoint: Hashable, Sendable {
    case folder(URL)
    case phone(PhoneStorageRef)

    var isPhone: Bool {
        if case .phone = self { return true }
        return false
    }

    var phoneRef: PhoneStorageRef? {
        if case .phone(let ref) = self { return ref }
        return nil
    }

    var folderURL: URL? {
        if case .folder(let url) = self { return url }
        return nil
    }
}

enum CompareFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case differences = "Differences"
    case onlyInLeft = "Only in Left"
    case onlyInRight = "Only in Right"
    case changed = "Changed"
    case identical = "Identical"

    var id: String { rawValue }

    func includes(_ status: CompareStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .differences:
            return status.isDifference
        case .onlyInLeft:
            return status == .onlyInLeft
        case .onlyInRight:
            return status == .onlyInRight
        case .changed:
            return [.differentSize, .differentDate, .differentContent, .typeMismatch].contains(status)
        case .identical:
            return status == .identical || status == .folderIdentical
        }
    }
}

/// One visible line of the two-pane comparison: the same relative path on both sides.
struct CompareRow: Identifiable {
    let node: CompareNode
    let depth: Int
    let isExpanded: Bool

    var id: String { node.id }
    var hasChildren: Bool { !node.children.isEmpty }
}

/// A copy or move waiting for the user's go-ahead.
struct PendingTransfer {
    var plan: TransferPlan
    var resolutions: [String: ConflictResolution]
    let sourceName: String
    let targetName: String
    let sourceIsPhone: Bool
    let targetIsPhone: Bool

    func resolution(for id: String) -> ConflictResolution { resolutions[id] ?? .skip }

    var replacingCount: Int {
        plan.conflicts.filter { resolution(for: $0.id) == .replace }.count
    }

    /// Nothing would change: every conflict skipped and nothing else to do.
    var hasWork: Bool {
        plan.items.contains { item in
            item.isConflict ? resolution(for: item.id) != .skip : true
        }
    }
}

/// What a finished transfer did, shown when something didn't go cleanly.
struct TransferOutcome: Identifiable {
    let id = UUID()
    let kind: TransferKind
    let direction: TransferDirection
    let report: TransferReport
}

/// Set from the Cancel button, read by the transfer on its own thread.
final class TransferCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock(); flag = true; lock.unlock()
    }
}

/// One two-pane comparison.
@MainActor
final class CompareSession: ObservableObject, Identifiable {
    let id = UUID()
    @Published var left: CompareEndpoint?
    @Published var right: CompareEndpoint?
    @Published var leftName = ""
    @Published var rightName = ""
    @Published var options = CompareOptions()
    /// Once the user picks a Compare-by mode, choosing a phone no longer changes it.
    var userPickedMode = false

    @Published var phase: ComparePhase = .idle
    @Published var stage: CompareStage = .scanning
    @Published var result: CompareResult?
    @Published var progress = CompareProgress()
    /// Scan progress while a side has to be read from scratch.
    @Published var leftScan: ScanProgress?
    @Published var rightScan: ScanProgress?
    /// When each side's listing was read, and whether it came from a scan made earlier.
    @Published var leftScannedAt: Date?
    @Published var rightScannedAt: Date?
    @Published var leftFromCache = false
    @Published var rightFromCache = false

    @Published var filter: CompareFilter = .differences
    @Published var showIgnored: Bool
    @Published var sort: CompareSort
    @Published var selectedIDs: Set<String> = []
    @Published var anchorID: String?
    @Published var expanded: Set<String> = []
    /// The visible rows, flattened: what the two panes show line by line.
    @Published private(set) var rows: [CompareRow] = []

    // Transfers.
    @Published var pending: PendingTransfer?
    @Published var transferRunning = false
    @Published var transferKind: TransferKind = .copy
    @Published var transferProgress: TransferProgress?
    @Published var outcome: TransferOutcome?
    /// A line for the status bar: what the last transfer did, or why nothing happened.
    @Published var notice: String?

    /// The file trees last used for this comparison, patched in place after a copy, move or delete
    /// so the next compare doesn't have to rescan a phone.
    var leftTree: FileNode?
    var rightTree: FileNode?

    @Published var pendingDeletion: DeletionPlan?
    /// True when `pendingDeletion` is for the left pane; false for the right.
    var deletionFromLeft = true
    @Published var deletionRunning = false

    var task: Task<Void, Never>?
    var generation = 0
    var transferTask: Task<Void, Never>?
    var transferCancel: TransferCancel?

    init(left: CompareEndpoint? = nil, right: CompareEndpoint? = nil, leftName: String = "", rightName: String = "") {
        self.left = left
        self.right = right
        self.leftName = leftName
        self.rightName = rightName
        self.sort = Self.loadSort()
        self.showIgnored = IgnorePreferences.showIgnored
        self.options.ignore = IgnorePreferences.load()
    }

    func setShowIgnored(_ on: Bool) {
        guard showIgnored != on else { return }
        showIgnored = on
        IgnorePreferences.showIgnored = on
        rebuildRows()
    }

    func applyIgnore(_ rules: IgnoreRules) {
        options.ignore = rules
        IgnorePreferences.save(rules)
    }

    var title: String {
        if leftName.isEmpty && rightName.isEmpty { return "New Comparison" }
        return "\(leftName.isEmpty ? "…" : leftName) ⇄ \(rightName.isEmpty ? "…" : rightName)"
    }

    var isRunning: Bool { phase == .comparing }
    var canCompare: Bool { left != nil && right != nil && !isRunning && !transferRunning }

    func endpoint(_ side: PaneSide) -> CompareEndpoint? { side == .left ? left : right }

    // MARK: Rows

    /// Click a column header: same column toggles direction, a new column starts at its default direction.
    func clickSort(_ field: CompareSortField) {
        var next = sort
        if next.field == field {
            next.ascending.toggle()
        } else {
            next.field = field
            next.ascending = field.defaultAscending
        }
        applySort(next)
    }

    func applySort(_ next: CompareSort) {
        guard next != sort else { return }
        sort = next
        Self.persist(sort)
        rebuildRows()
    }

    /// Rebuilds the flat list from the result, the current sort, the filter and which folders are open.
    func rebuildRows() {
        guard let result else {
            rows = []
            return
        }
        result.root.sortRecursively(sort)
        var passing: Set<String>?
        if filter != .all {
            var ids = Set<String>()
            func mark(_ node: CompareNode) -> Bool {
                if !showIgnored, node.status == .ignored { return false }
                var any = filter.includes(node.status)
                for child in node.children where mark(child) { any = true }
                if any { ids.insert(node.id) }
                return any
            }
            for child in result.root.children { _ = mark(child) }
            passing = ids
        }
        var flat: [CompareRow] = []
        func visit(_ node: CompareNode, depth: Int) {
            if !showIgnored, node.status == .ignored { return }
            if let passing, !passing.contains(node.id) { return }
            let open = expanded.contains(node.id) && !node.children.isEmpty
            flat.append(CompareRow(node: node, depth: depth, isExpanded: open))
            if open {
                for child in node.children { visit(child, depth: depth + 1) }
            }
        }
        for child in result.root.children { visit(child, depth: 0) }
        rows = flat
    }

    func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        rebuildRows()
    }

    func expandAll() {
        guard let result else { return }
        var ids = Set<String>()
        func walk(_ node: CompareNode) {
            if !node.children.isEmpty { ids.insert(node.id) }
            for child in node.children { walk(child) }
        }
        for child in result.root.children { walk(child) }
        expanded = ids
        rebuildRows()
    }

    func collapseAll() {
        expanded = []
        rebuildRows()
    }

    /// Opens the top-level folders that have something to show, so a fresh result isn't one closed folder.
    func expandTopLevelDifferences() {
        guard let result else { return }
        expanded = Set(result.root.children.filter { !$0.children.isEmpty && $0.status != .folderIdentical }.map(\.id))
    }

    // MARK: Selection

    /// Click, ⌘-click (toggle) and ⇧-click (range) on a row.
    func click(_ id: String, command: Bool, shift: Bool) {
        if shift, let anchor = anchorID,
           let a = rows.firstIndex(where: { $0.id == anchor }),
           let b = rows.firstIndex(where: { $0.id == id }) {
            let range = Set(rows[min(a, b)...max(a, b)].map(\.id))
            selectedIDs = command ? selectedIDs.union(range) : range
        } else if command {
            if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
            anchorID = id
        } else {
            selectedIDs = [id]
            anchorID = id
        }
    }

    func selectAllVisible() {
        selectedIDs = Set(rows.map(\.id))
    }

    /// Selected rows that are still on screen, in screen order.
    var selectedNodes: [CompareNode] {
        rows.filter { selectedIDs.contains($0.id) }.map(\.node)
    }

    func node(withID id: String) -> CompareNode? {
        func find(_ nodes: [CompareNode]) -> CompareNode? {
            for node in nodes {
                if node.id == id { return node }
                if id.hasPrefix(node.id + "/"), let found = find(node.children) { return found }
            }
            return nil
        }
        return result.flatMap { find($0.root.children) }
    }

    var selectedNode: CompareNode? {
        guard let id = selectedIDs.first else { return nil }
        return node(withID: id)
    }

    /// Bytes that would leave `side` if the selection were transferred from it.
    func selectedSize(from side: PaneSide) -> Int64 {
        let nodes = selectedNodes
        return nodes.reduce(0) { total, node in
            let s = side == .left ? node.left : node.right
            return total + (s?.displaySize ?? 0)
        }
    }

    // MARK: Transfer choices

    func setResolution(_ resolution: ConflictResolution, for id: String) {
        pending?.resolutions[id] = resolution
    }

    func setResolutionForAll(_ resolution: ConflictResolution) {
        guard let conflicts = pending?.plan.conflicts else { return }
        for item in conflicts { pending?.resolutions[item.id] = resolution }
    }

    // MARK: Sort persistence

    private static let sortFieldKey = "MacDiskMap.compareSortField"
    private static let sortAscendingKey = "MacDiskMap.compareSortAscending"
    private static let sortSideKey = "MacDiskMap.compareSortSide"
    private static let sortFoldersFirstKey = "MacDiskMap.compareFoldersFirst"

    static func loadSort() -> CompareSort {
        let defaults = UserDefaults.standard
        let field = defaults.string(forKey: sortFieldKey).flatMap(CompareSortField.init(rawValue:)) ?? .name
        let ascending: Bool
        if defaults.object(forKey: sortAscendingKey) != nil {
            ascending = defaults.bool(forKey: sortAscendingKey)
        } else {
            ascending = field.defaultAscending
        }
        let side = defaults.string(forKey: sortSideKey).flatMap(CompareSortSide.init(rawValue:)) ?? .both
        let foldersFirst = defaults.bool(forKey: sortFoldersFirstKey)
        return CompareSort(field: field, ascending: ascending, side: side, foldersFirst: foldersFirst)
    }

    static func persist(_ sort: CompareSort) {
        let defaults = UserDefaults.standard
        defaults.set(sort.field.rawValue, forKey: sortFieldKey)
        defaults.set(sort.ascending, forKey: sortAscendingKey)
        defaults.set(sort.side.rawValue, forKey: sortSideKey)
        defaults.set(sort.foldersFirst, forKey: sortFoldersFirstKey)
    }
}
