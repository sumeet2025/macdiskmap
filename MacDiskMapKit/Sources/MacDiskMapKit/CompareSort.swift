import Foundation

/// Which column the two-pane comparison is sorted by. The same order is applied
/// to every folder level, so both panes stay aligned.
public enum CompareSortField: String, Sendable, Hashable, CaseIterable {
    case name
    case status
    case size
    case sizeDifference
    case modificationDate

    /// First-click direction: A–Z and differences-first go upward; sizes and dates go biggest/newest first.
    public var defaultAscending: Bool {
        switch self {
        case .name, .status: return true
        case .size, .sizeDifference, .modificationDate: return false
        }
    }
}

/// For Size and Modified: which side's value to use.
public enum CompareSortSide: String, Sendable, Hashable, CaseIterable {
    /// The larger size, or the newer date, of the two sides. One-sided rows use the value that exists.
    case both
    case left
    case right
}

/// Sort settings for a comparison tree.
public struct CompareSort: Sendable, Hashable {
    public var field: CompareSortField
    public var ascending: Bool
    public var side: CompareSortSide
    public var foldersFirst: Bool

    public init(
        field: CompareSortField = .name,
        ascending: Bool? = nil,
        side: CompareSortSide = .both,
        foldersFirst: Bool = false
    ) {
        self.field = field
        self.ascending = ascending ?? field.defaultAscending
        self.side = side
        self.foldersFirst = foldersFirst
    }

    /// Differences first: only-left, only-right, then other differences, then identical.
    public static func statusRank(_ status: CompareStatus) -> Int {
        switch status {
        case .onlyInLeft: return 0
        case .onlyInRight: return 1
        case .identical, .folderIdentical: return 3
        case .ignored: return 4
        case .differentSize, .differentDate, .differentContent, .typeMismatch,
             .folderWithDifferences, .unreadable:
            return 2
        }
    }

    /// Display size used for Size sorting: the larger of both sides, or a chosen side.
    /// A one-sided row uses whichever value exists.
    public static func sortSize(of node: CompareNode, side: CompareSortSide) -> Int64 {
        pick(left: node.left?.displaySize, right: node.right?.displaySize, side: side, prefer: max) ?? 0
    }

    /// Absolute size gap. A one-sided row uses the size that exists (the other side counts as 0).
    public static func sizeDifference(of node: CompareNode) -> Int64 {
        abs((node.left?.displaySize ?? 0) - (node.right?.displaySize ?? 0))
    }

    /// Date used for Modified sorting: the newer of both sides, or a chosen side.
    /// A one-sided row uses the date that exists; a missing date is treated as the distant past.
    public static func sortDate(of node: CompareNode, side: CompareSortSide) -> Date {
        let value = pick(left: node.left?.modificationDate, right: node.right?.modificationDate, side: side, prefer: max)
        return value ?? .distantPast
    }

    /// Whether `a` should be listed before `b` under `sort`.
    public static func precedes(_ a: CompareNode, _ b: CompareNode, sort: CompareSort) -> Bool {
        if sort.foldersFirst, a.isDirectory != b.isDirectory {
            return a.isDirectory
        }
        switch sort.field {
        case .name:
            return namePrecedes(a.name, b.name, ascending: sort.ascending)
        case .status:
            let ra = statusRank(a.status), rb = statusRank(b.status)
            if ra != rb { return sort.ascending ? ra < rb : ra > rb }
            return namePrecedes(a.name, b.name, ascending: true)
        case .size:
            let sa = sortSize(of: a, side: sort.side)
            let sb = sortSize(of: b, side: sort.side)
            if sa != sb { return sort.ascending ? sa < sb : sa > sb }
            return namePrecedes(a.name, b.name, ascending: true)
        case .sizeDifference:
            let da = sizeDifference(of: a), db = sizeDifference(of: b)
            if da != db { return sort.ascending ? da < db : da > db }
            return namePrecedes(a.name, b.name, ascending: true)
        case .modificationDate:
            let da = sortDate(of: a, side: sort.side)
            let db = sortDate(of: b, side: sort.side)
            if da != db { return sort.ascending ? da < db : da > db }
            return namePrecedes(a.name, b.name, ascending: true)
        }
    }

    private static func namePrecedes(_ a: String, _ b: String, ascending: Bool) -> Bool {
        let order = a.localizedStandardCompare(b)
        if order == .orderedSame { return false }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }

    private static func pick<T>(left: T?, right: T?, side: CompareSortSide, prefer: (T, T) -> T) -> T? {
        switch side {
        case .left: return left ?? right
        case .right: return right ?? left
        case .both:
            switch (left, right) {
            case let (l?, r?): return prefer(l, r)
            case let (l?, nil): return l
            case let (nil, r?): return r
            case (nil, nil): return nil
            }
        }
    }
}

extension CompareNode {
    /// Sorts every folder level in place. Selection and expansion stay put because they key on path IDs.
    public func sortRecursively(_ sort: CompareSort) {
        children.sort { CompareSort.precedes($0, $1, sort: sort) }
        for child in children where !child.children.isEmpty {
            child.sortRecursively(sort)
        }
    }
}
