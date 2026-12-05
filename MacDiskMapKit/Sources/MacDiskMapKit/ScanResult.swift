import Foundation

/// Options for `DiskScanner`.
public struct ScanOptions: Sendable, Hashable {
    /// Don't enter directories that are mount points of other volumes (external drives under /Volumes,
    /// network shares, disk images).
    public var stayOnOneVolume: Bool = true
    /// Skip the `/System/Volumes/Data/...` twins of APFS firmlinks so boot-volume scans don't double count.
    public var skipFirmlinkTwins: Bool = true
    /// Number of directories read in parallel.
    public var maxConcurrentDirectories: Int = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
    /// When enabled, matching names are omitted from the tree (cheap: checked against the listing).
    /// Off by default; Compare has its own ignore list.
    public var ignore: IgnoreRules = .disabled

    public init() {}
}

/// Live progress while scanning.
public struct ScanProgress: Sendable, Hashable {
    public var filesScanned: Int = 0
    public var directoriesScanned: Int = 0
    /// Allocated bytes seen so far (hard links counted once).
    public var allocatedBytes: Int64 = 0
    /// Logical bytes seen so far.
    public var logicalBytes: Int64 = 0
    public var unreadableItems: Int = 0
    public var currentPath: String = ""

    public init() {}

    public var itemsScanned: Int { filesScanned + directoriesScanned }
}

/// The finished scan.
public struct ScanResult: @unchecked Sendable {
    public let root: FileNode
    public let progress: ScanProgress
    public let duration: TimeInterval
    /// Paths that could not be read (capped), e.g. folders blocked without Full Disk Access.
    public let unreadablePaths: [String]
    /// Unreadable items whose error was a permission error.
    public let permissionDeniedCount: Int

    public var hasUnreadableItems: Bool { progress.unreadableItems > 0 }
}
