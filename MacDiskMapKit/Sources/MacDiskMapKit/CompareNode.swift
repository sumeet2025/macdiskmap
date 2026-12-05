import Foundation

/// Result of comparing one relative path between the left and right folders.
public enum CompareStatus: String, Sendable, Hashable, CaseIterable {
    /// Present on both sides with the same size (and same content, when content checking is on).
    case identical
    case onlyInLeft
    case onlyInRight
    /// Files on both sides with different sizes.
    case differentSize
    /// Files on both sides with the same size but different modification dates (content check off).
    case differentDate
    /// Files on both sides with the same size but different SHA-256 content.
    case differentContent
    /// One side is a folder and the other is a file (or symlink).
    case typeMismatch
    /// A folder present on both sides that contains differences below it.
    case folderWithDifferences
    /// A folder present on both sides whose contents are identical.
    case folderIdentical
    /// Couldn't be read on one or both sides.
    case unreadable
    /// Name matches the ignore list; skipped when diffing, showing or copying a folder.
    case ignored

    public var title: String {
        switch self {
        case .identical: return "Identical"
        case .onlyInLeft: return "Only in Left"
        case .onlyInRight: return "Only in Right"
        case .differentSize: return "Different Size"
        case .differentDate: return "Different Date"
        case .differentContent: return "Different Content"
        case .typeMismatch: return "Different Type"
        case .folderWithDifferences: return "Folder Differs"
        case .folderIdentical: return "Identical"
        case .unreadable: return "Unreadable"
        case .ignored: return "Ignored"
        }
    }

    /// True for statuses that mean the two sides are not the same.
    public var isDifference: Bool {
        switch self {
        case .identical, .folderIdentical, .ignored: return false
        default: return true
        }
    }
}

/// Metadata for one side of a compared item.
public struct CompareSide: Sendable, Hashable {
    public let url: URL
    public let kind: ItemKind
    /// Content length of the item itself (0 for folders).
    public let logicalSize: Int64
    public let allocatedSize: Int64
    public let modificationDate: Date?
    public let isReadable: Bool
    /// Content length of the item and everything below it. Filled when comparing scanned trees;
    /// 0 for folders when comparing URLs directly.
    public var subtreeSize: Int64
    /// Files and folders below this item. Filled when comparing scanned trees.
    public var itemCount: Int
    /// The item's ID on its device: the MTP object handle for phone items (0 for a storage root),
    /// the inode for local items scanned into a tree, 0 when comparing URLs directly.
    public let objectID: UInt64

    public init(
        url: URL,
        kind: ItemKind,
        logicalSize: Int64,
        allocatedSize: Int64,
        modificationDate: Date?,
        isReadable: Bool,
        subtreeSize: Int64 = 0,
        itemCount: Int = 0,
        objectID: UInt64 = 0
    ) {
        self.url = url
        self.kind = kind
        self.logicalSize = logicalSize
        self.allocatedSize = allocatedSize
        self.modificationDate = modificationDate
        self.isReadable = isReadable
        self.subtreeSize = subtreeSize
        self.itemCount = itemCount
        self.objectID = objectID
    }

    /// Size to show in a row: the folder total for folders, the file length for files.
    public var displaySize: Int64 { kind == .directory ? subtreeSize : logicalSize }

    /// True for items on a phone (or anything else that isn't a local file URL).
    public var isLocal: Bool { url.isFileURL }
}

/// One row of a folder comparison: a relative path and what was found on each side.
public final class CompareNode: Identifiable, @unchecked Sendable {
    /// Relative path from the compared roots ("" for the roots themselves).
    public let id: String
    public let name: String
    public internal(set) var left: CompareSide?
    public internal(set) var right: CompareSide?
    public internal(set) var status: CompareStatus
    public internal(set) var children: [CompareNode] = []
    public private(set) weak var parent: CompareNode?

    public init(relativePath: String, name: String, left: CompareSide?, right: CompareSide?, status: CompareStatus) {
        self.id = relativePath
        self.name = name
        self.left = left
        self.right = right
        self.status = status
    }

    public var isDirectory: Bool {
        (left?.kind == .directory) || (right?.kind == .directory)
    }

    /// Children for SwiftUI's hierarchical `Table`; nil marks a leaf row.
    public var outlineChildren: [CompareNode]? {
        children.isEmpty ? nil : children
    }

    public func append(child: CompareNode) {
        child.parent = self
        children.append(child)
    }

    public var pathFromRoot: [CompareNode] {
        var chain: [CompareNode] = [self]
        var current = self
        while let p = current.parent {
            chain.append(p)
            current = p
        }
        return chain.reversed()
    }

    /// The descendant at a "/"-separated path from this node, or this node when `relativePath` is empty.
    public func node(atRelativePath relativePath: String) -> CompareNode? {
        if relativePath.isEmpty { return self }
        var current = self
        for name in relativePath.split(separator: "/").map(String.init) {
            guard let next = current.children.first(where: { $0.name == name }) else { return nil }
            current = next
        }
        return current
    }

    /// Removes the left or right side of the descendant at `relativePath`. An empty path is this node.
    /// Drops the row when both sides are gone. Walks folder statuses and totals back up to the root.
    @discardableResult
    public func drop(relativePath: String, left dropLeft: Bool) -> CompareNode? {
        guard let target = node(atRelativePath: relativePath) else { return nil }
        if dropLeft { target.left = nil } else { target.right = nil }
        if target.left == nil && target.right == nil, let parent = target.parent, !target.id.isEmpty {
            parent.children.removeAll { $0 === target }
            parent.recomputeUpward()
            return target
        }
        target.recomputeUpward()
        return target
    }

    /// Post-order: folder status from children, then parent totals.
    public func recomputeUpward() {
        for child in children { } // statuses of children are already current
        if left == nil && right == nil {
            status = .unreadable
        } else if left == nil {
            status = .onlyInRight
        } else if right == nil {
            status = .onlyInLeft
        } else if left?.kind == .directory && right?.kind == .directory {
            status = children.contains { $0.status.isDifference } ? .folderWithDifferences : .folderIdentical
        }
        // files with both sides still present keep the status they had.
        refreshSideTotals()
        parent?.recomputeUpward()
    }

    /// Folder totals shown in the pane header: the sum of what's still in this subtree.
    public func refreshSideTotals() {
        func total(_ pick: (CompareNode) -> CompareSide?) -> (Int64, Int) {
            var bytes: Int64 = 0
            var items = 0
            func walk(_ n: CompareNode) {
                guard let s = pick(n) else { return }
                if s.kind == .directory {
                    items += 1
                    for c in n.children { walk(c) }
                } else {
                    items += 1
                    bytes += s.logicalSize
                }
            }
            for c in children { walk(c) }
            return (bytes, items)
        }
        if left?.kind == .directory {
            let (b, i) = total(\.left)
            left?.subtreeSize = b
            left?.itemCount = i
        }
        if right?.kind == .directory {
            let (b, i) = total(\.right)
            right?.subtreeSize = b
            right?.itemCount = i
        }
    }
}
