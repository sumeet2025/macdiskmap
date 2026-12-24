import Foundation

/// A folder or file the safety rules call safe to clean.
public struct ReclaimItem: Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let why: String

    public init(path: String, size: Int64, why: String) {
        self.path = path
        self.size = size
        self.why = why
    }

    public var name: String { (path as NSString).lastPathComponent }
}

/// A rough idea of how much space could be freed. Parts that weren't checked are nil.
public struct ReclaimEstimate: Sendable, Equatable {
    /// Green (safe to clean) items in the scan.
    public var safeBytes: Int64
    /// Extra copies of duplicate files outside the green items, or nil before a duplicate search.
    public var duplicateBytes: Int64?
    /// What emptying the Vault would free.
    public var vaultBytes: Int64

    public init(safeBytes: Int64, duplicateBytes: Int64?, vaultBytes: Int64) {
        self.safeBytes = safeBytes
        self.duplicateBytes = duplicateBytes
        self.vaultBytes = vaultBytes
    }

    public var totalBytes: Int64 { safeBytes + (duplicateBytes ?? 0) + vaultBytes }
}

public enum ReclaimEstimator {
    /// The top-most green items under `root`, biggest first. Inside a green folder nothing else is
    /// listed, so nothing is counted twice. Protected folders aren't entered.
    public static func safeItems(in root: FileNode, classifier: SafetyClassifier, mode: SizeMode,
                                 isCancelled: () -> Bool = { false }) -> [ReclaimItem]? {
        var items: [ReclaimItem] = []
        var stack = [root]
        while let node = stack.popLast() {
            if isCancelled() { return nil }
            guard node.url.isFileURL, !node.isDuplicateHardLink else { continue }
            let path = node.id
            let verdict = classifier.classify(path, remember: false)
            switch verdict.level {
            case .safe:
                let size = node.size(mode)
                if size > 0 { items.append(ReclaimItem(path: path, size: size, why: verdict.why)) }
            case .protected where verdict.rule?.locked == true && verdict.rule?.scope == .tree:
                continue // nothing under /System and friends can be green
            // "/" is locked but only the folder itself (.exact), so its children are still checked.
            default:
                if node.isDirectory { stack.append(contentsOf: node.children) }
            }
        }
        return items.sorted { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
    }

    /// Bytes freed by keeping one copy of each duplicate, not counting copies inside `safePaths`
    /// (they're already in the green total).
    public static func duplicateBytes(_ groups: [DuplicateGroup], excludingUnder safePaths: [String]) -> Int64 {
        let prefixes = safePaths.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let exact = Set(safePaths)
        func isInsideSafe(_ path: String) -> Bool {
            exact.contains(path) || prefixes.contains { path.hasPrefix($0) }
        }
        return groups.reduce(0) { total, group in
            let outside = group.files.filter { !isInsideSafe($0.path) }.count
            return total + group.size * Int64(max(0, outside - 1))
        }
    }

    /// Bytes in `vaultItems` that came from `scanRootPath` (or below it).
    /// When `scanRootPath` is `"/"`, only items in `homeVaultRoot` (the startup disk's vault)
    /// are counted so items on mounted external volumes aren't added to the startup disk total.
    public static func vaultBytes(for vaultItems: [VaultItem],
                                  under scanRootPath: String,
                                  homeVaultRoot: String = VaultLocator().homeVaultRoot) -> Int64 {
        let root = VaultLocator.clean(scanRootPath)
        if root == "/" {
            let cleanHome = VaultLocator.clean(homeVaultRoot)
            return vaultItems.reduce(0) { total, item in
                VaultLocator.clean(item.vaultRoot) == cleanHome ? total + item.size : total
            }
        }
        let prefix = root + "/"
        return vaultItems.reduce(0) { total, item in
            let orig = VaultLocator.clean(item.originalPath)
            return (orig == root || orig.hasPrefix(prefix)) ? total + item.size : total
        }
    }
}
