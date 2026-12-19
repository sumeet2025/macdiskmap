import Foundation

/// A kind of cleanup inside the four safety levels. Categories don't add colours; they say
/// what sort of thing an item is, so a filter can show just caches, installers and so on.
public enum CleanupCategory: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case caches
    case developerLeftovers
    case logsAndCrashes
    case installers
    case downloads
    case trash
    case duplicates
    case deviceBackups
    case largeFiles
    case oldFiles

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .caches: return "Caches"
        case .developerLeftovers: return "Developer leftovers"
        case .logsAndCrashes: return "Logs and crash reports"
        case .installers: return "Installers"
        case .downloads: return "Downloads"
        case .trash: return "Trash"
        case .duplicates: return "Duplicates"
        case .deviceBackups: return "Old iPhone/iPad backups"
        case .largeFiles: return "Large files"
        case .oldFiles: return "Old files"
        }
    }
}

/// What the Show menu asks the tree and treemap to show.
public enum CleanupFilter: Hashable, Sendable {
    /// Everything, as scanned.
    case all
    /// Items the safety rules mark safe to clean.
    case safeToClean
    /// Items the safety rules mark check first.
    case checkFirst
    /// Items in one cleanup category.
    case category(CleanupCategory)

    public var title: String {
        switch self {
        case .all: return "All"
        case .safeToClean: return SafetyLevel.safe.title
        case .checkFirst: return SafetyLevel.checkFirst.title
        case .category(let category): return category.title
        }
    }

    public var isActive: Bool { self != .all }
}

/// Thresholds for the large-file and old-file categories.
public struct CleanupThresholds: Hashable, Sendable {
    /// Files at least this big are large: 100 MB.
    public var largeFileBytes: Int64
    /// Files not changed for longer than this are old: one year.
    public var oldFileAge: TimeInterval

    public init(largeFileBytes: Int64 = 100 * 1024 * 1024, oldFileAge: TimeInterval = 365 * 24 * 60 * 60) {
        self.largeFileBytes = largeFileBytes
        self.oldFileAge = oldFileAge
    }

    public static let standard = CleanupThresholds()
}

/// Puts scanned items into cleanup categories.
public struct CleanupCategorizer: Sendable {
    public let homeDirectory: String
    public var thresholds: CleanupThresholds

    public init(homeDirectory: String = NSHomeDirectory(), thresholds: CleanupThresholds = .standard) {
        self.homeDirectory = SafetyClassifier.clean(homeDirectory)
        self.thresholds = thresholds
    }

    /// The categories `node` belongs to by itself, not counting duplicates (those come from a
    /// duplicate search). An item inside a category folder, such as a file in Caches, is in that
    /// category too.
    public func categories(of node: FileNode, sizeMode: SizeMode, now: Date = Date()) -> Set<CleanupCategory> {
        var result: Set<CleanupCategory> = []
        let lower = SafetyClassifier.components(SafetyClassifier.clean(node.url.path)).map { $0.lowercased() }
        let home = SafetyClassifier.components(homeDirectory).map { $0.lowercased() }

        if contains(lower, ["library", "caches"]) && !contains(lower, ["coresimulator", "caches"]) {
            result.insert(.caches)
        }
        let developerNames: Set<String> = ["deriveddata", "node_modules", ".build", "__pycache__"]
        if lower.contains(where: developerNames.contains)
            || contains(lower, ["xcode", "ios devicesupport"])
            || contains(lower, ["coresimulator", "caches"]) {
            result.insert(.developerLeftovers)
        }
        if contains(lower, ["library", "logs"]) || lower.first == "cores" {
            result.insert(.logsAndCrashes)
        }
        if !node.isDirectory, let name = lower.last,
           [".pkg", ".xip", ".dmg"].contains(where: { name.hasSuffix($0) && name.count > $0.count }) {
            result.insert(.installers)
        }
        if lower.contains(".trash") || lower.contains(".trashes") {
            result.insert(.trash)
        }
        if contains(lower, ["mobilesync", "backup"]) {
            result.insert(.deviceBackups)
        }

        if node.kind == .file && !node.isDuplicateHardLink {
            let large = node.size(sizeMode) >= thresholds.largeFileBytes
            let old = isOld(node, now: now)
            if large { result.insert(.largeFiles) }
            if old { result.insert(.oldFiles) }
            if isInsideDownloads(lower, home: home) && (large || old) {
                result.insert(.downloads)
            }
        }
        return result
    }

    func isOld(_ node: FileNode, now: Date) -> Bool {
        guard let date = node.modificationDate else { return false }
        return now.timeIntervalSince(date) > thresholds.oldFileAge
    }

    /// Under ~/Downloads, but not ~/Downloads itself.
    private func isInsideDownloads(_ lower: [String], home: [String]) -> Bool {
        let prefix = home + ["downloads"]
        return lower.count > prefix.count && Array(lower.prefix(prefix.count)) == prefix
    }

    private func contains(_ parts: [String], _ sequence: [String]) -> Bool {
        guard parts.count >= sequence.count else { return false }
        for start in 0...(parts.count - sequence.count)
        where Array(parts[start..<(start + sequence.count)]) == sequence {
            return true
        }
        return false
    }
}

/// One matching item: the top-most item that matches the filter.
public struct CleanupMatch: Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let size: Int64

    public init(path: String, size: Int64) {
        self.path = path
        self.size = size
    }
}

/// What a filter leaves visible in one scan.
public struct CleanupFilterResult: Sendable {
    public let filter: CleanupFilter
    /// Top-most matching items, biggest first. Nothing inside a match is listed again.
    public let matches: [CleanupMatch]
    /// Matches, everything inside a match, and the folders leading to them.
    public let visibleIDs: Set<String>
    /// The top-most matches.
    public let matchIDs: Set<String>
    /// Matching bytes inside each visible folder that isn't a match itself (a container).
    public let containerBytes: [String: Int64]
    /// Size of all matches together, each byte once.
    public let totalBytes: Int64
    /// The Duplicates filter was asked for before a duplicate search finished.
    public let needsDuplicateSearch: Bool

    public var matchCount: Int { matches.count }

    /// Whether `node` should be shown. The scan root is always shown.
    public func isVisible(_ node: FileNode) -> Bool {
        node.parent == nil || visibleIDs.contains(node.id)
    }

    /// Whether `node` is a match or inside one, so its whole contents are shown.
    public func isMatchOrInside(_ node: FileNode) -> Bool {
        var current: FileNode? = node
        while let n = current {
            if matchIDs.contains(n.id) { return true }
            current = n.parent
        }
        return false
    }

    /// The size to draw `node` with in a filtered treemap: its own size for a match or anything
    /// inside one, and the matching bytes inside it for a container.
    public func displayedSize(_ node: FileNode, mode: SizeMode) -> Int64 {
        if isMatchOrInside(node) { return node.size(mode) }
        return containerBytes[node.id] ?? 0
    }

    /// The children of `folder` to show, in the folder's current order.
    public func visibleChildren(of folder: FileNode) -> [FileNode] {
        if isMatchOrInside(folder) { return folder.children }
        return folder.children.filter { visibleIDs.contains($0.id) }
    }
}

public enum CleanupFilterEngine {
    /// Works out which items match `filter` and which folders stay visible as containers.
    ///
    /// Rules:
    /// - A matching item is shown with everything inside it.
    /// - Only the top-most match counts, so a match inside another match isn't counted twice.
    /// - A folder that doesn't match but holds matches stays visible as a container, showing only
    ///   the matching items and the folders that lead to them.
    /// - Locked protected areas such as /System aren't entered, and hard-link twins aren't matched.
    /// - The scan itself isn't changed.
    ///
    /// `duplicatePaths` are the files in duplicate groups, or nil if no duplicate search has finished.
    /// Returns nil if cancelled.
    public static func apply(_ filter: CleanupFilter, to root: FileNode, classifier: SafetyClassifier,
                             mode: SizeMode, duplicatePaths: Set<String>? = nil,
                             categorizer: CleanupCategorizer? = nil, now: Date = Date(),
                             isCancelled: () -> Bool = { false }) -> CleanupFilterResult? {
        if filter == .all {
            return CleanupFilterResult(filter: filter, matches: [], visibleIDs: [], matchIDs: [],
                                       containerBytes: [:], totalBytes: root.size(mode), needsDuplicateSearch: false)
        }
        if filter == .category(.duplicates) && duplicatePaths == nil {
            return CleanupFilterResult(filter: filter, matches: [], visibleIDs: [], matchIDs: [],
                                       containerBytes: [:], totalBytes: 0, needsDuplicateSearch: true)
        }
        let categorizer = categorizer ?? CleanupCategorizer(homeDirectory: classifier.homeDirectory)
        let duplicates = duplicatePaths ?? []

        func matches(_ node: FileNode, verdict: SafetyVerdict?) -> Bool {
            guard !node.isDuplicateHardLink else { return false }
            switch filter {
            case .all:
                return false
            case .safeToClean:
                return (verdict ?? classifier.classify(node.id, remember: false)).level == .safe
            case .checkFirst:
                return (verdict ?? classifier.classify(node.id, remember: false)).level == .checkFirst
            case .category(.duplicates):
                return duplicates.contains(node.id)
            case .category(let category):
                return categorizer.categories(of: node, sizeMode: mode, now: now).contains(category)
            }
        }

        var matchesFound: [CleanupMatch] = []
        var visible: Set<String> = [root.id]
        var matchIDs: Set<String> = []
        var containerBytes: [String: Int64] = [:]
        var cancelled = false

        func showSubtree(_ node: FileNode) {
            visible.insert(node.id)
            for child in node.children { showSubtree(child) }
        }

        /// Returns the matching bytes at or below `node`, or nil if nothing there is visible.
        func visit(_ node: FileNode) -> Int64? {
            if cancelled { return nil }
            if isCancelled() { cancelled = true; return nil }
            guard node.url.isFileURL, !node.isSkippedMountPoint, !node.isSkippedFirmlinkTwin else { return nil }
            // Nothing inside locked protected areas such as /System is offered for cleanup.
            var verdict: SafetyVerdict?
            if node.parent != nil {
                let v = classifier.classify(node.id, remember: false)
                if v.level == .protected && v.rule?.locked == true && v.rule?.scope == .tree { return nil }
                verdict = v
            }
            if matches(node, verdict: verdict) {
                let size = node.size(mode)
                matchesFound.append(CleanupMatch(path: node.id, size: size))
                matchIDs.insert(node.id)
                showSubtree(node)
                return size
            }
            guard node.isDirectory else { return nil }
            var total: Int64 = 0
            var any = false
            for child in node.children {
                if let bytes = visit(child) {
                    any = true
                    total += bytes
                }
            }
            guard any else { return nil }
            visible.insert(node.id)
            containerBytes[node.id] = total
            return total
        }

        _ = visit(root)
        if cancelled { return nil }
        let sorted = matchesFound.sorted { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
        let total = matchIDs.contains(root.id) ? root.size(mode) : (containerBytes[root.id] ?? 0)
        return CleanupFilterResult(filter: filter, matches: sorted, visibleIDs: visible, matchIDs: matchIDs,
                                   containerBytes: containerBytes, totalBytes: total, needsDuplicateSearch: false)
    }
}
