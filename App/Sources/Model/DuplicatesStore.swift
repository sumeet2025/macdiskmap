import Foundation
import SwiftUI
import AppKit
import MacDiskMapKit

/// Which folders of a scan the duplicate search looks in.
enum DuplicateScope: Hashable {
    /// The folder the treemap is zoomed into.
    case currentFolder
    /// The user's home folder.
    case home
    /// Folders picked with Choose Folders… (paths).
    case folders([String])
    /// Everything in the scan.
    case wholeScan
}

/// The minimum file size choices in the duplicate search.
enum DuplicateMinimumSize: Int64, CaseIterable, Identifiable {
    case all = 1
    case kb100 = 102_400
    case mb1 = 1_048_576
    case mb10 = 10_485_760

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .all: return "All sizes"
        case .kb100: return "100 KB"
        case .mb1: return "1 MB"
        case .mb10: return "10 MB"
        }
    }
}

/// Duplicate search for one scan: progress, results and which copies are picked for removal.
@MainActor
final class DuplicatesStore: ObservableObject {
    enum Phase {
        case idle
        case running(DuplicateProgress?)
        case finished
    }

    static let commonFolderNames = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]

    let sessionKey: String
    let rootName: String

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var report = DuplicateReport()
    @Published var filter: DuplicateFinder.Filter = .all {
        didSet {
            // Photos & videos can't show Documents, Archives and the like.
            if filter == .photosAndVideos, let category = categoryFilter, category != .pictures, category != .videos {
                categoryFilter = nil
            }
        }
    }
    /// Show only one kind of file, or nil for all kinds.
    @Published var categoryFilter: DuplicateFileCategory?
    /// Paths picked for removal.
    @Published var selected: Set<String> = []
    @Published var keepRule: DuplicateKeepRule = .oldest
    /// Shown when a pick was refused, such as selecting every copy in a group.
    @Published var notice: String?

    // MARK: Search options

    @Published private(set) var scope: DuplicateScope = .wholeScan
    @Published var minimumSize: DuplicateMinimumSize = .kb100
    @Published var exclusions = DuplicateExclusions()
    /// The filter the finished results were searched with.
    @Published private(set) var searchedFilter: DuplicateFinder.Filter = .all
    /// What the finished results cover, for the header.
    @Published private(set) var searchedScopeTitle = ""
    /// Folders the finished results were searched in.
    @Published private(set) var searchedPaths: [String] = []
    /// The minimum file size the finished results were searched with.
    @Published private(set) var searchedMinimumSize: Int64 = 1
    /// How the list is ordered.
    @Published var sortOrder: DuplicateSortOrder = .wastedSpace

    /// The group and copy shown in the side-by-side preview.
    @Published var focusedGroupID: String?
    @Published var focusedFilePath: String?

    private var scanRoot: FileNode?
    private var focusedFolder: FileNode?
    private var scopeChosen = false

    private var cancel: TransferCancel?
    /// When the current (or last) search started.
    @Published private(set) var startedAt: Date?
    /// When the search stopped, finished or was cancelled; nil while it runs.
    @Published private(set) var endedAt: Date?

    init(sessionKey: String, rootName: String) {
        self.sessionKey = sessionKey
        self.rootName = rootName
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// The latest progress of a running search.
    var progress: DuplicateProgress? {
        if case .running(let progress) = phase { return progress }
        return nil
    }

    /// Seconds the search has been running, frozen once it stops.
    func elapsed(at now: Date = Date()) -> TimeInterval {
        guard let startedAt else { return 0 }
        return max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    /// "Searching for duplicates… 0:18 · About 25s left". For places that show the search in the background.
    func runningStatus(at now: Date = Date()) -> String {
        var text = "Searching for duplicates… \(DuplicateTiming.elapsedString(elapsed(at: now)))"
        if let scope = runningScopeTitle {
            text += " in \(scope)"
        }
        if let left = progress?.estimatedSecondsLeft(at: now) {
            text += " · \(DuplicateTiming.remainingString(left))"
        }
        return text
    }

    private var runningScopeTitle: String?

    var hasResults: Bool {
        if case .finished = phase { return true }
        return false
    }

    /// True when the results only cover photos and videos, but All files is selected.
    var resultsArePhotosOnly: Bool {
        hasResults && searchedFilter == .photosAndVideos && filter == .all
    }

    /// Groups matching the All files / Photos & videos choice and the minimum size, in the chosen order,
    /// before the file-type filter. The stats strip uses these so every kind stays listed.
    var groupsBeforeCategory: [DuplicateGroup] {
        var result = filter == .all ? report.groups : report.groups.filter(\.isPhotoOrVideo)
        if hasResults {
            result = DuplicateStats.filter(result, minimumSize: minimumSize.rawValue)
        }
        return sortOrder.sorted(result)
    }

    /// The groups shown in the list and preview.
    var groups: [DuplicateGroup] {
        let result = groupsBeforeCategory
        guard let categoryFilter else { return result }
        return result.filter { DuplicateFileCategory.of($0) == categoryFilter }
    }

    /// Clicks a kind of file to show only it; clicking it again shows all kinds.
    func toggleCategory(_ category: DuplicateFileCategory) {
        categoryFilter = categoryFilter == category ? nil : category
    }

    var wastedBytesBeforeCategory: Int64 { groupsBeforeCategory.reduce(0) { $0 + $1.wastedBytes } }

    /// True when the minimum size is now smaller than what the results were searched with,
    /// so smaller duplicates can only be found by searching again.
    var resultsMissSmallerFiles: Bool {
        hasResults && minimumSize.rawValue < searchedMinimumSize
    }

    var searchedMinimumSizeTitle: String {
        DuplicateMinimumSize(rawValue: searchedMinimumSize)?.title ?? SizeFormatter.string(searchedMinimumSize)
    }

    /// Duplicates by kind of file, for the stats strip, before the file-type filter.
    var categoryStats: [DuplicateCategoryStat] {
        DuplicateStats.byCategory(groupsBeforeCategory)
    }

    /// The group shown in the preview, if it's still in the visible results.
    var focusedGroup: DuplicateGroup? {
        guard let focusedGroupID else { return nil }
        return groups.first { $0.id == focusedGroupID }
    }

    func focus(_ group: DuplicateGroup, file: DuplicateFile? = nil) {
        focusedGroupID = group.id
        focusedFilePath = file?.path ?? group.files.first?.path
    }

    var wastedBytes: Int64 { groups.reduce(0) { $0 + $1.wastedBytes } }

    /// Every duplicate group regardless of the filter, for the reclaimable-space estimate.
    var totalWastedBytes: Int64 { report.wastedBytes }

    /// Only copies in the visible groups count, so hidden groups can't be moved to the Vault unseen.
    var visibleSelection: Set<String> {
        let visible = Set(groups.flatMap { $0.files.map(\.path) })
        return selected.intersection(visible)
    }

    var selectedBytes: Int64 { DuplicateFinder.bytes(of: visibleSelection, in: groups) }

    // MARK: Scope

    /// The folder the treemap is zoomed into, if it's below the scan root and is a folder.
    var currentFolder: FileNode? {
        guard let scanRoot, let focusedFolder, focusedFolder.id != scanRoot.id else { return nil }
        var node: FileNode? = focusedFolder
        while let n = node, !n.isDirectory { node = n.parent }
        guard let node, node.id != scanRoot.id else { return nil }
        return node
    }

    var homeFolder: FileNode? {
        guard let scanRoot else { return nil }
        let home = (NSHomeDirectory() as NSString).standardizingPath
        guard home.count > 1 else { return nil }
        if scanRoot.id == home { return nil }
        if let node = scanRoot.node(withID: home), node.isDirectory { return node }
        return nil
    }

    /// Common folders in the home folder that are in this scan.
    var commonFolders: [FileNode] {
        guard let scanRoot else { return [] }
        let home = homeFolder ?? (scanRoot.id == (NSHomeDirectory() as NSString).standardizingPath ? scanRoot : nil)
        guard let home else { return [] }
        return Self.commonFolderNames.compactMap { name in
            home.children.first { $0.name == name && $0.isDirectory }
        }
    }

    /// Updates the scan and focus. Until the user picks a scope, the default is the focused
    /// folder when zoomed in, otherwise Home when the scan is the startup disk, otherwise the whole scan.
    func updateContext(root: FileNode, focus: FileNode?) {
        scanRoot = root
        focusedFolder = focus
        guard !scopeChosen else { return }
        if currentFolder != nil {
            scope = .currentFolder
        } else if root.id == "/", homeFolder != nil {
            scope = .home
        } else {
            scope = .wholeScan
        }
    }

    func choose(scope newScope: DuplicateScope) {
        scopeChosen = true
        scope = newScope
        notice = nil
    }

    /// Picks folders chosen in the open panel. Folders outside the scan are ignored, with a note.
    func chooseFolders(_ urls: [URL]) {
        guard let scanRoot else { return }
        var paths: [String] = []
        var outside: [String] = []
        for url in urls {
            let path = (url.path as NSString).standardizingPath
            if let node = scanRoot.node(withID: path) ?? scanRoot.node(withID: url.path), node.isDirectory {
                if !paths.contains(node.id) { paths.append(node.id) }
            } else {
                outside.append(url.lastPathComponent)
            }
        }
        if !paths.isEmpty { choose(scope: .folders(paths)) }
        if !outside.isEmpty {
            notice = "\(outside.joined(separator: ", ")) \(outside.count == 1 ? "isn't" : "aren't") in this scan. Rescan a folder that contains \(outside.count == 1 ? "it" : "them") to search there."
        }
    }

    /// Searches one folder of this scan, for Find Duplicates in This Folder.
    /// A folder that is the scan root searches the whole scan.
    func searchFolder(_ folder: FileNode) {
        guard let scanRoot else { return }
        if folder.id == scanRoot.id {
            choose(scope: .wholeScan)
        } else {
            choose(scope: .folders([folder.id]))
        }
        start()
    }

    /// The folders the current scope searches.
    var scopeNodes: [FileNode] {
        guard let scanRoot else { return [] }
        switch scope {
        case .currentFolder:
            return [currentFolder ?? scanRoot]
        case .home:
            return [homeFolder ?? scanRoot]
        case .folders(let paths):
            let nodes = paths.compactMap { scanRoot.node(withID: $0) }
            return nodes.isEmpty ? [scanRoot] : nodes
        case .wholeScan:
            return [scanRoot]
        }
    }

    var scopeTitle: String { Self.title(for: scopeNodes, root: scanRoot) }

    static func title(for nodes: [FileNode], root: FileNode?) -> String {
        let home = (NSHomeDirectory() as NSString).standardizingPath
        func name(_ node: FileNode) -> String {
            if node.id == home { return "~" }
            if let root, node.id == root.id { return displayName(root) }
            return node.name
        }
        if nodes.isEmpty, let root { return displayName(root) }
        return nodes.map(name).joined(separator: ", ")
    }

    static func displayName(_ root: FileNode) -> String {
        if root.id == "/" { return "the whole startup disk (/)" }
        return root.name.isEmpty ? root.id : root.name
    }

    // MARK: Searching

    /// Starts a search of the current scope with the current options.
    func start() {
        guard scanRoot != nil else { return }
        let roots = scopeNodes
        cancel?.set()
        let flag = TransferCancel()
        cancel = flag
        phase = .running(nil)
        startedAt = Date()
        endedAt = nil
        selected = []
        if notice?.contains("isn't in this scan") != true && notice?.contains("aren't in this scan") != true { notice = nil }
        let title = scopeTitle
        runningScopeTitle = title
        let searchFilter = filter
        let searchMinimum = minimumSize.rawValue
        let finder = DuplicateFinder(filter: searchFilter, minimumSize: searchMinimum, exclusions: exclusions)
        let classifier = SafetyClassifier()
        let paths = roots.map(\.id)
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> DuplicateReport in
                let throttle = ProgressThrottle()
                return finder.find(in: roots, progress: { progress in
                    guard throttle.shouldSend(progress) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.cancel === flag, self.isRunning else { return }
                        self.phase = .running(progress)
                    }
                }, isCancelled: { flag.isSet }, isProtected: { path in
                    let verdict = classifier.classify(path)
                    // Rules that only protect a folder itself (like /Users or the home folder) don't cover what's inside.
                    return verdict.level == .protected && verdict.rule?.scope != .exact
                })
            }.value
            guard let self, self.cancel === flag else { return }
            self.cancel = nil
            self.endedAt = Date()
            if result.cancelled {
                self.phase = .idle
            } else {
                self.report = result
                self.searchedFilter = searchFilter
                self.searchedMinimumSize = searchMinimum
                self.focusedGroupID = nil
                self.focusedFilePath = nil
                self.categoryFilter = nil
                self.searchedScopeTitle = title
                self.searchedPaths = paths
                self.phase = .finished
            }
        }
    }

    func stop() {
        cancel?.set()
        cancel = nil
        if isRunning { endedAt = Date() }
        phase = searchedPaths.isEmpty ? .idle : .finished
    }

    /// Picks every copy but one in each visible group, never protected files. Picks in groups that
    /// aren't shown are kept, so batches picked under another filter aren't lost.
    func autoSelect(rule: DuplicateKeepRule, isProtected: (String) -> Bool) {
        keepRule = rule
        let visible = Set(groups.flatMap { $0.files.map(\.path) })
        selected = selected.subtracting(visible).union(DuplicateFinder.autoSelect(groups, rule: rule, isProtected: isProtected))
        notice = nil
    }

    /// How many copies in this group are marked for removal.
    func selectedCount(in group: DuplicateGroup) -> Int {
        group.files.filter { selected.contains($0.path) }.count
    }

    /// Marks every copy but the one kept by `keepRule` in just this group, never protected files.
    func selectExtras(in group: DuplicateGroup, isProtected: (String) -> Bool) {
        selected.formUnion(DuplicateFinder.autoSelect([group], rule: keepRule, isProtected: isProtected))
        notice = nil
    }

    /// Unmarks every copy in just this group.
    func clearSelection(in group: DuplicateGroup) {
        selected.subtract(group.files.map(\.path))
        notice = nil
    }

    /// Clears the marks in the groups that are shown, keeping marks in hidden groups.
    func clearVisibleSelection() {
        selected.subtract(visibleSelection)
    }

    /// Toggles one copy, refusing to pick the last unpicked copy in its group.
    func toggle(_ file: DuplicateFile, in group: DuplicateGroup) {
        if selected.contains(file.path) {
            selected.remove(file.path)
            notice = nil
            return
        }
        let others = group.files.filter { $0.path != file.path }
        if others.allSatisfy({ selected.contains($0.path) }) {
            notice = "Keep at least one copy of “\(file.name)”."
            NSSound.beep()
            return
        }
        selected.insert(file.path)
        notice = nil
    }

    /// Drops removed files from the results; groups with one copy left disappear.
    func removeDeleted(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        report.groups = report.groups.compactMap { group in
            let files = group.files.filter { !paths.contains($0.path) }
            return files.count > 1 ? DuplicateGroup(id: group.id, size: group.size, files: files) : nil
        }
        selected.subtract(paths)
    }
}

/// Limits progress updates to about ten a second. Called from several hashing threads.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSent = Date.distantPast

    func shouldSend(_ progress: DuplicateProgress) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(lastSent) > 0.1 || progress.fraction >= 1 else { return false }
        lastSent = now
        return true
    }
}
