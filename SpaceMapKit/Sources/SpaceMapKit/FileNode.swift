import Foundation

/// What a scanned item is.
public enum ItemKind: String, Sendable, Hashable {
    case directory
    case file
    case symbolicLink
    /// Sockets, devices, FIFOs.
    case other
}

/// Which size the UI is showing.
public enum SizeMode: String, Sendable, Hashable, CaseIterable {
    /// Space actually used on disk (allocated blocks). Default, matches Finder's "on disk".
    case allocated
    /// The file's content length (apparent size).
    case logical

    public var title: String {
        switch self {
        case .allocated: return "Size on Disk"
        case .logical: return "File Size"
        }
    }
}

/// One file or folder in a scan result.
///
/// A reference type so a scan of millions of items doesn't copy subtrees, and so the UI can
/// keep stable identity for selection. After `DiskScanner.scan` returns, the tree is only
/// mutated by `sort(using:mode:)` on the main actor.
public final class FileNode: Identifiable, @unchecked Sendable {
    /// Stable within one scan: the item's full path.
    public let id: String
    public let url: URL
    public let name: String
    public let kind: ItemKind
    public private(set) weak var parent: FileNode?
    public internal(set) var children: [FileNode] = []

    /// Content length of this item itself (not its children).
    public internal(set) var ownLogicalSize: Int64 = 0
    /// Allocated bytes of this item itself.
    public internal(set) var ownAllocatedSize: Int64 = 0
    /// Content length of this item and everything below it.
    public internal(set) var logicalSize: Int64 = 0
    /// Allocated bytes of this item and everything below it, each hard-linked inode counted once.
    public internal(set) var allocatedSize: Int64 = 0

    /// Regular files in this subtree (a hard-linked file counts once per name, like Finder's item count).
    public internal(set) var fileCount: Int = 0
    /// Folders in this subtree, not counting this folder itself.
    public internal(set) var folderCount: Int = 0
    /// Files and folders below this item.
    public var itemCount: Int { fileCount + folderCount }

    public internal(set) var modificationDate: Date?

    /// `false` when the item (or its folder listing) couldn't be read. Sizes below it are missing.
    public internal(set) var isReadable: Bool = true
    /// A directory on another mounted volume that was not entered because the scan stays on one volume.
    public internal(set) var isSkippedMountPoint: Bool = false
    /// A file with more than one hard link whose inode was already counted earlier in this scan.
    public internal(set) var isDuplicateHardLink: Bool = false
    /// A directory that is an APFS firmlink duplicate (the `/System/Volumes/Data/...` twin) and was not entered.
    public internal(set) var isSkippedFirmlinkTwin: Bool = false

    let deviceID: UInt64
    let inode: UInt64

    /// The ID the item has on its device: the MTP object handle for a phone item, the inode for a
    /// local one.
    public var objectID: UInt64 { inode }

    init(url: URL, name: String, kind: ItemKind, deviceID: UInt64, inode: UInt64) {
        self.id = url.path
        self.url = url
        self.name = name
        self.kind = kind
        self.deviceID = deviceID
        self.inode = inode
    }

    public var isDirectory: Bool { kind == .directory }

    /// Children for SwiftUI's hierarchical `Table`: `nil` marks a leaf row (no disclosure triangle).
    public var outlineChildren: [FileNode]? {
        isDirectory && !children.isEmpty ? children : nil
    }

    public func size(_ mode: SizeMode) -> Int64 {
        switch mode {
        case .allocated: return allocatedSize
        case .logical: return logicalSize
        }
    }

    /// This item's share of its parent, 0...1. The root returns 1.
    public func fractionOfParent(_ mode: SizeMode) -> Double {
        guard let parent else { return 1 }
        let total = parent.size(mode)
        guard total > 0 else { return 0 }
        return Double(size(mode)) / Double(total)
    }

    /// Bytes this item adds to its parent's allocated total (0 for a duplicate hard link).
    var allocatedContribution: Int64 {
        isDuplicateHardLink ? 0 : ownAllocatedSize
    }

    func append(child: FileNode) {
        child.parent = self
        children.append(child)
    }

    /// Path from the scan root down to this node, root first.
    public var pathFromRoot: [FileNode] {
        var chain: [FileNode] = [self]
        var current = self
        while let p = current.parent {
            chain.append(p)
            current = p
        }
        return chain.reversed()
    }

    /// Finds a descendant (or self) by path.
    public func node(withID id: String) -> FileNode? {
        if self.id == id { return self }
        // Only descend where the path can be.
        for child in children where id == child.id || id.hasPrefix(child.id.hasSuffix("/") ? child.id : child.id + "/") {
            if let found = child.node(withID: id) { return found }
        }
        return nil
    }

    /// An independent copy of this subtree (the copy's root has no parent). Lets background work, such
    /// as a comparison, read a scan that the main actor may re-sort in the meantime.
    public func snapshot() -> FileNode {
        let copy = FileNode(url: url, name: name, kind: kind, deviceID: deviceID, inode: inode)
        copy.ownLogicalSize = ownLogicalSize
        copy.ownAllocatedSize = ownAllocatedSize
        copy.logicalSize = logicalSize
        copy.allocatedSize = allocatedSize
        copy.fileCount = fileCount
        copy.folderCount = folderCount
        copy.modificationDate = modificationDate
        copy.isReadable = isReadable
        copy.isSkippedMountPoint = isSkippedMountPoint
        copy.isDuplicateHardLink = isDuplicateHardLink
        copy.isSkippedFirmlinkTwin = isSkippedFirmlinkTwin
        copy.children.reserveCapacity(children.count)
        for child in children { copy.append(child: child.snapshot()) }
        return copy
    }

    /// Recomputes totals bottom-up. Called once when the scan finishes.
    func aggregate() {
        // A duplicate hard link adds nothing in either mode: its inode is counted once per scan.
        var logical = isDuplicateHardLink ? 0 : ownLogicalSize
        var allocated = allocatedContribution
        var files = kind == .file ? 1 : 0
        var folders = 0
        for child in children {
            child.aggregate()
            logical += child.logicalSize
            allocated += child.allocatedSize
            files += child.fileCount
            folders += child.isDirectory ? child.folderCount + 1 : child.folderCount
        }
        logicalSize = logical
        allocatedSize = allocated
        fileCount = files
        folderCount = folders
    }

    /// Number of unreadable items in this subtree, including itself.
    public var unreadableCount: Int {
        (isReadable ? 0 : 1) + children.reduce(0) { $0 + $1.unreadableCount }
    }
}

// MARK: - Sorting

public enum FileNodeSortField: String, Sendable, Hashable {
    case name
    case size
    case itemCount
    case modificationDate
}

public struct FileNodeSort: Sendable, Hashable {
    public var field: FileNodeSortField
    public var ascending: Bool

    public init(field: FileNodeSortField = .size, ascending: Bool = false) {
        self.field = field
        self.ascending = ascending
    }
}

extension FileNode {
    /// Sorts every level of the tree. Folders and files are sorted together, like TreeSize / WinDirStat.
    public func sortRecursively(_ sort: FileNodeSort, mode: SizeMode) {
        children.sort { a, b in
            let result = FileNode.compare(a, b, sort: sort, mode: mode)
            return result
        }
        for child in children where !child.children.isEmpty {
            child.sortRecursively(sort, mode: mode)
        }
    }

    private static func compare(_ a: FileNode, _ b: FileNode, sort: FileNodeSort, mode: SizeMode) -> Bool {
        let ascending = sort.ascending
        switch sort.field {
        case .name:
            let order = a.name.localizedStandardCompare(b.name)
            if order == .orderedSame { return false }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        case .size:
            let sa = a.size(mode), sb = b.size(mode)
            if sa == sb { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? sa < sb : sa > sb
        case .itemCount:
            let ca = a.fileCount + a.folderCount, cb = b.fileCount + b.folderCount
            if ca == cb { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? ca < cb : ca > cb
        case .modificationDate:
            let da = a.modificationDate ?? .distantPast, db = b.modificationDate ?? .distantPast
            if da == db { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? da < db : da > db
        }
    }
}
