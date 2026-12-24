import Foundation

/// How two files with the same size are judged.
public enum CompareMode: String, Sendable, Hashable, CaseIterable, Identifiable {
    /// Same size means identical; dates and contents are ignored.
    case size
    /// Same size and modification date (within the date tolerance) means identical.
    case sizeAndDate
    /// Same SHA-256 contents means identical. Mac files only; a phone side falls back to size and date.
    case contents

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .size: return "Size only"
        case .sizeAndDate: return "Size and date"
        case .contents: return "Contents (Mac only)"
        }
    }
}

public struct CompareOptions: Sendable, Hashable {
    /// Also compare SHA-256 hashes of files that have the same size. Slower because it reads file contents.
    public var compareContents: Bool = false
    /// Two modification dates within this many seconds count as equal (some file systems store whole seconds).
    public var dateTolerance: TimeInterval = 2.0
    /// Compare modification dates at all. When off (and content check off), same-size files are "identical".
    public var compareDates: Bool = true
    /// Treat dates that differ by a whole number of hours (1...14) as the same, within `dateTolerance`.
    /// Catches a UTC date read as local time, or the other way around, which is common with phones.
    public var ignoreHourTimezoneOffsets: Bool = true
    /// Names skipped on both sides before diffing. Enabled with the usual junk patterns by default.
    public var ignore: IgnoreRules = .defaults

    public init() {}

    public init(mode: CompareMode, dateTolerance: TimeInterval = 2.0, ignoreHourTimezoneOffsets: Bool = true) {
        self.dateTolerance = dateTolerance
        self.ignoreHourTimezoneOffsets = ignoreHourTimezoneOffsets
        self.mode = mode
    }

    /// The three-way choice shown in the Compare toolbar. Keeps `compareDates` / `compareContents` in step.
    public var mode: CompareMode {
        get {
            if compareContents { return .contents }
            if compareDates { return .sizeAndDate }
            return .size
        }
        set {
            compareContents = newValue == .contents
            compareDates = newValue == .sizeAndDate
        }
    }

    /// True when `a` and `b` count as the same modification date under these options.
    public func datesMatch(_ a: Date, _ b: Date) -> Bool {
        Self.datesMatch(a, b, tolerance: dateTolerance, ignoreHourTimezoneOffsets: ignoreHourTimezoneOffsets)
    }

    public static func datesMatch(_ a: Date, _ b: Date, tolerance: TimeInterval, ignoreHourTimezoneOffsets: Bool) -> Bool {
        let delta = abs(a.timeIntervalSince(b))
        if delta <= tolerance { return true }
        guard ignoreHourTimezoneOffsets else { return false }
        let hour = 3600.0
        let hours = (delta / hour).rounded()
        return hours >= 1 && hours <= 14 && abs(delta - hours * hour) <= tolerance
    }
}

public struct CompareProgress: Sendable, Hashable {
    public var itemsCompared: Int = 0
    public var bytesHashed: Int64 = 0
    public var currentPath: String = ""

    public init() {}
}

/// Counts by status over the whole comparison (files and folders, excluding the two roots).
public struct CompareSummary: Sendable, Hashable {
    public var counts: [CompareStatus: Int] = [:]
    public var leftBytes: Int64 = 0
    public var rightBytes: Int64 = 0

    public init() {}

    public subscript(status: CompareStatus) -> Int { counts[status] ?? 0 }

    public var differenceCount: Int {
        counts.filter { $0.key.isDifference }.values.reduce(0, +)
    }

    /// Items skipped by the ignore list (an ignored folder counts once, not its contents).
    public var ignoredCount: Int { counts[.ignored] ?? 0 }
}

public struct CompareResult: @unchecked Sendable {
    public let root: CompareNode
    public let leftRoot: URL
    public let rightRoot: URL
    public let summary: CompareSummary
    public let options: CompareOptions
    public let duration: TimeInterval
    public let finishedAt: Date
}

/// Compares two folders recursively by relative path.
public struct FolderComparer: Sendable {
    public init() {}

    public enum CompareError: Error, LocalizedError, Equatable {
        case notDirectory(String)

        public var errorDescription: String? {
            switch self {
            case .notDirectory(let path): return "“\(path)” isn't a folder that can be read."
            }
        }
    }

    public func compare(
        left: URL,
        right: URL,
        options: CompareOptions = CompareOptions(),
        progress: (@Sendable (CompareProgress) -> Void)? = nil
    ) async throws -> CompareResult {
        let leftPath = left.standardizedFileURL.path
        let rightPath = right.standardizedFileURL.path
        try Self.checkDirectory(leftPath)
        try Self.checkDirectory(rightPath)

        let start = Date()
        let cancel = CompareCancelFlag()
        let context = CompareContext(options: options, cancel: cancel, progressHandler: progress)
        let leftSide = Self.side(forPath: leftPath)
        let rightSide = Self.side(forPath: rightPath)
        let root = CompareNode(relativePath: "", name: "", left: leftSide, right: rightSide, status: .folderIdentical)

        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try Self.compareDirectory(node: root, leftPath: leftPath, rightPath: rightPath, context: context)
            }.value
        } onCancel: {
            cancel.set()
        }
        try context.checkCancellation()

        root.status = root.children.contains { $0.status.isDifference } ? .folderWithDifferences : .folderIdentical
        var summary = CompareSummary()
        Self.summarize(root, into: &summary, isRoot: true)

        return CompareResult(
            root: root,
            leftRoot: URL(fileURLWithPath: leftPath, isDirectory: true),
            rightRoot: URL(fileURLWithPath: rightPath, isDirectory: true),
            summary: summary,
            options: options,
            duration: Date().timeIntervalSince(start),
            finishedAt: Date()
        )
    }

    /// Compares two scanned trees (local folders, drives, or an Android phone's storage) by name at
    /// each level. Sizes and modification dates come from the scans, so nothing is read from disk
    /// unless `options.compareContents` is on and both items are local files.
    public func compare(
        leftTree: FileNode,
        rightTree: FileNode,
        options: CompareOptions = CompareOptions(),
        progress: (@Sendable (CompareProgress) -> Void)? = nil
    ) async throws -> CompareResult {
        let start = Date()
        let cancel = CompareCancelFlag()
        let context = CompareContext(options: options, cancel: cancel, progressHandler: progress)
        let root = CompareNode(
            relativePath: "",
            name: "",
            left: Self.side(of: leftTree),
            right: Self.side(of: rightTree),
            status: .folderIdentical
        )

        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try Self.compareTrees(node: root, left: leftTree, right: rightTree, context: context)
            }.value
        } onCancel: {
            cancel.set()
        }
        try context.checkCancellation()

        root.status = root.children.contains { $0.status.isDifference } ? .folderWithDifferences : .folderIdentical
        var summary = CompareSummary()
        Self.summarize(root, into: &summary, isRoot: true)

        return CompareResult(
            root: root,
            leftRoot: leftTree.url,
            rightRoot: rightTree.url,
            summary: summary,
            options: options,
            duration: Date().timeIntervalSince(start),
            finishedAt: Date()
        )
    }

    // MARK: - Internals

    static func side(of node: FileNode) -> CompareSide {
        CompareSide(
            url: node.url,
            kind: node.kind,
            logicalSize: node.kind == .directory ? 0 : node.ownLogicalSize,
            allocatedSize: node.ownAllocatedSize,
            modificationDate: node.modificationDate,
            isReadable: node.isReadable,
            subtreeSize: node.kind == .directory ? node.logicalSize : node.ownLogicalSize,
            itemCount: node.itemCount,
            objectID: node.inode
        )
    }

    /// Canonical NFC form for matching filenames across filesystems (e.g. macOS NFD vs Android/Linux NFC).
    static func normalizedName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }

    /// Aligns the children of `left` and `right` by name and attaches one row per name to `node`.
    static func compareTrees(node: CompareNode, left: FileNode?, right: FileNode?, context: CompareContext) throws {
        try context.checkCancellation()

        var leftByName: [String: FileNode] = [:]
        var rightByName: [String: FileNode] = [:]
        for child in left?.children ?? [] { leftByName[normalizedName(child.name)] = child }
        for child in right?.children ?? [] { rightByName[normalizedName(child.name)] = child }

        let names = Set(leftByName.keys).union(rightByName.keys)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for name in names {
            try context.checkCancellation()
            let relative = node.id.isEmpty ? name : node.id + "/" + name
            let l = leftByName[name]
            let r = rightByName[name]
            let leftSide = l.map { side(of: $0) }
            let rightSide = r.map { side(of: $0) }

            if context.options.ignore.matches(name) {
                let child = CompareNode(relativePath: relative, name: name, left: leftSide, right: rightSide, status: .ignored)
                node.append(child: child)
                context.noteItem(path: relative)
                continue
            }

            let status = try classify(left: leftSide, right: rightSide, context: context)
            let child = CompareNode(relativePath: relative, name: name, left: leftSide, right: rightSide, status: status)
            node.append(child: child)
            context.noteItem(path: relative)

            let leftIsDir = l?.kind == .directory
            let rightIsDir = r?.kind == .directory
            if leftIsDir || rightIsDir {
                if (leftIsDir && r == nil) || (rightIsDir && l == nil) || (leftIsDir && rightIsDir) {
                    try compareTrees(
                        node: child,
                        left: leftIsDir ? l : nil,
                        right: rightIsDir ? r : nil,
                        context: context
                    )
                    if leftIsDir && rightIsDir {
                        child.status = child.children.contains { $0.status.isDifference } ? .folderWithDifferences : .folderIdentical
                    }
                }
            }
        }
    }

    static func checkDirectory(_ path: String) throws {
        let (status, info) = POSIX.statPath(path) // follow a symlinked root
        guard status == 0, POSIX.kind(of: info.st_mode) == .directory else {
            throw CompareError.notDirectory(path)
        }
    }

    static func side(forPath path: String) -> CompareSide? {
        let (status, info) = POSIX.lstatPath(path)
        guard status == 0 else { return nil }
        let kind = POSIX.kind(of: info.st_mode)
        return CompareSide(
            url: URL(fileURLWithPath: path),
            kind: kind,
            logicalSize: kind == .directory ? 0 : Int64(info.st_size),
            allocatedSize: POSIX.allocatedBytes(info),
            modificationDate: POSIX.modificationDate(info),
            isReadable: true
        )
    }

    /// Compares the contents of two directories and attaches children to `node`.
    static func compareDirectory(node: CompareNode, leftPath: String?, rightPath: String?, context: CompareContext) throws {
        try context.checkCancellation()

        var leftByName: [String: String] = [:]
        var rightByName: [String: String] = [:]
        var unreadable = false
        if let leftPath {
            switch POSIX.directoryEntryNames(leftPath) {
            case .success(let names):
                for raw in names { leftByName[normalizedName(raw)] = raw }
            case .failure: unreadable = true
            }
        }
        if let rightPath {
            switch POSIX.directoryEntryNames(rightPath) {
            case .success(let names):
                for raw in names { rightByName[normalizedName(raw)] = raw }
            case .failure: unreadable = true
            }
        }

        let names = Set(leftByName.keys).union(rightByName.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for name in names {
            try context.checkCancellation()
            let relative = node.id.isEmpty ? name : node.id + "/" + name
            let childLeftPath = leftPath.flatMap { lp in leftByName[name].map { (lp as NSString).appendingPathComponent($0) } }
            let childRightPath = rightPath.flatMap { rp in rightByName[name].map { (rp as NSString).appendingPathComponent($0) } }
            let leftSide = childLeftPath.flatMap { side(forPath: $0) }
            let rightSide = childRightPath.flatMap { side(forPath: $0) }

            if context.options.ignore.matches(name) {
                let child = CompareNode(relativePath: relative, name: name, left: leftSide, right: rightSide, status: .ignored)
                node.append(child: child)
                context.noteItem(path: relative)
                continue
            }

            let status = try classify(left: leftSide, right: rightSide, context: context)
            let child = CompareNode(relativePath: relative, name: name, left: leftSide, right: rightSide, status: status)
            node.append(child: child)
            context.noteItem(path: relative)

            let leftIsDir = leftSide?.kind == .directory
            let rightIsDir = rightSide?.kind == .directory
            if leftIsDir || rightIsDir {
                // Descend into folders present on one or both sides (a type mismatch isn't descended).
                if (leftIsDir && rightSide == nil) || (rightIsDir && leftSide == nil) || (leftIsDir && rightIsDir) {
                    try compareDirectory(
                        node: child,
                        leftPath: leftIsDir ? childLeftPath : nil,
                        rightPath: rightIsDir ? childRightPath : nil,
                        context: context
                    )
                    if leftIsDir && rightIsDir {
                        child.status = child.children.contains { $0.status.isDifference } ? .folderWithDifferences : .folderIdentical
                    }
                }
            }
        }

        if unreadable {
            node.status = .unreadable
        }
    }

    static func classify(left: CompareSide?, right: CompareSide?, context: CompareContext) throws -> CompareStatus {
        switch (left, right) {
        case (nil, nil):
            return .unreadable
        case (.some, nil):
            return .onlyInLeft
        case (nil, .some):
            return .onlyInRight
        case let (.some(l), .some(r)):
            let lDir = l.kind == .directory
            let rDir = r.kind == .directory
            if lDir != rDir { return .typeMismatch }
            if lDir && rDir { return .folderIdentical } // refined after children are compared

            if l.logicalSize != r.logicalSize { return .differentSize }

            if context.options.compareContents && l.kind == .file && r.kind == .file && l.isLocal && r.isLocal {
                let lh = try SHA256Hasher.hexDigestOfFile(at: l.url.path, isCancelled: { context.isCancelled })
                let rh = try SHA256Hasher.hexDigestOfFile(at: r.url.path, isCancelled: { context.isCancelled })
                context.noteHashed(bytes: l.logicalSize + r.logicalSize)
                guard let lh, let rh else { return .unreadable }
                return lh == rh ? .identical : .differentContent
            }

            if context.options.compareDates, let ld = l.modificationDate, let rd = r.modificationDate {
                if !context.options.datesMatch(ld, rd) {
                    return .differentDate
                }
            }
            return .identical
        }
    }

    static func summarize(_ node: CompareNode, into summary: inout CompareSummary, isRoot: Bool) {
        if !isRoot {
            summary.counts[node.status, default: 0] += 1
            if let l = node.left, l.kind != .directory { summary.leftBytes += l.logicalSize }
            if let r = node.right, r.kind != .directory { summary.rightBytes += r.logicalSize }
        }
        for child in node.children {
            summarize(child, into: &summary, isRoot: false)
        }
    }
}

final class CompareContext: @unchecked Sendable {
    let options: CompareOptions
    let cancel: CompareCancelFlag
    private let progressHandler: (@Sendable (CompareProgress) -> Void)?
    private var progress = CompareProgress()
    private var lastReport = Date.distantPast

    init(options: CompareOptions, cancel: CompareCancelFlag = CompareCancelFlag(),
         progressHandler: (@Sendable (CompareProgress) -> Void)?) {
        self.options = options
        self.cancel = cancel
        self.progressHandler = progressHandler
    }

    var isCancelled: Bool { cancel.isSet || Task.isCancelled }

    func checkCancellation() throws {
        if isCancelled { throw CancellationError() }
    }

    func noteItem(path: String) {
        progress.itemsCompared += 1
        progress.currentPath = path
        report()
    }

    func noteHashed(bytes: Int64) {
        progress.bytesHashed += bytes
    }

    private func report() {
        guard let progressHandler else { return }
        let now = Date()
        if now.timeIntervalSince(lastReport) >= 0.15 {
            lastReport = now
            progressHandler(progress)
        }
    }
}

final class CompareCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func set() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
