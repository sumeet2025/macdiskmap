import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// One copy of a duplicated file.
public struct DuplicateFile: Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let modificationDate: Date?

    public init(path: String, size: Int64, modificationDate: Date?) {
        self.path = path
        self.size = size
        self.modificationDate = modificationDate
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
    public var isPhotoOrVideo: Bool { DuplicateFinder.mediaExtensions.contains((path as NSString).pathExtension.lowercased()) }
}

/// Files with identical contents.
public struct DuplicateGroup: Hashable, Sendable, Identifiable {
    /// The SHA-256 of the contents.
    public let id: String
    /// Size of one copy.
    public let size: Int64
    /// Sorted by path.
    public let files: [DuplicateFile]

    public init(id: String, size: Int64, files: [DuplicateFile]) {
        self.id = id
        self.size = size
        self.files = files.sorted { $0.path < $1.path }
    }

    /// Space freed by keeping one copy.
    public var wastedBytes: Int64 { size * Int64(max(0, files.count - 1)) }
    public var isPhotoOrVideo: Bool { files.first?.isPhotoOrVideo ?? false }
}

public struct DuplicateReport: Sendable {
    /// Biggest waste first.
    public var groups: [DuplicateGroup] = []
    public var filesChecked = 0
    public var unreadable: [String] = []
    public var cancelled = false

    public init() {}

    public var wastedBytes: Int64 { groups.reduce(0) { $0 + $1.wastedBytes } }
    public var duplicateFileCount: Int { groups.reduce(0) { $0 + $1.files.count } }
}

public struct DuplicateProgress: Sendable {
    public enum Phase: Sendable { case grouping, partialHash, fullHash }
    public var phase: Phase
    public var done: Int
    public var total: Int
    /// Bytes read so far in this phase, and the bytes this phase will read in total.
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    /// When this phase started, so the time left can be estimated from this phase's own speed.
    public var phaseStartedAt: Date? = nil

    /// Share of this phase done, by bytes when known, otherwise by files.
    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return total > 0 ? min(1, Double(done) / Double(total)) : 0
    }

    public init(phase: Phase, done: Int, total: Int, bytesDone: Int64 = 0, bytesTotal: Int64 = 0, phaseStartedAt: Date? = nil) {
        self.phase = phase
        self.done = done
        self.total = total
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.phaseStartedAt = phaseStartedAt
    }

    /// Seconds left in this phase, or nil while there isn't enough progress for a fair guess:
    /// at least 3 seconds into the phase, and at least 1% done, 10 MB read or 5 files done.
    public func estimatedSecondsLeft(at now: Date = Date()) -> TimeInterval? {
        guard let start = phaseStartedAt, phase != .grouping else { return nil }
        let elapsed = now.timeIntervalSince(start)
        let f = fraction
        guard elapsed >= 3, f > 0, f < 1 else { return nil }
        guard f >= 0.01 || bytesDone >= 10 * 1024 * 1024 || done >= 5 else { return nil }
        return elapsed * (1 - f) / f
    }

    public var title: String {
        switch phase {
        case .grouping: return "Grouping files by size…"
        case .partialHash: return "Comparing the start and end of \(total.formatted()) files…"
        case .fullHash: return "Checking \(total.formatted()) possible duplicates in full…"
        }
    }
}

/// Which copy to keep when selecting duplicates automatically.
public enum DuplicateKeepRule: String, CaseIterable, Sendable, Identifiable {
    case oldest, newest, shortestPath
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .oldest: return "Keep the oldest"
        case .newest: return "Keep the newest"
        case .shortestPath: return "Keep the shortest path"
        }
    }
}

/// Folders the duplicate search can leave out. All are left out by default, because they hold
/// huge numbers of files that are rarely worth comparing and make a search of "/" take hours.
public struct DuplicateExclusions: Hashable, Sendable {
    /// macOS itself and protected places: /System, /usr, /bin, /sbin, /Library, /private,
    /// /Applications, /opt, ~/Library, plus anything a protected safety rule covers
    /// as a whole (such as Keychains or a Photos library). /Users and home folders are kept.
    /// /Volumes itself is left out, so other mounted drives aren't searched from the startup disk,
    /// but a drive or folder under /Volumes that is searched directly is searched normally.
    public var systemAndProtected: Bool
    /// App bundles and other packages, such as .app, .framework, .photoslibrary or .xcodeproj.
    public var appBundles: Bool
    /// Developer and cache folders, such as .git, node_modules, DerivedData, .build or Caches.
    public var developerAndCaches: Bool

    public init(systemAndProtected: Bool = true, appBundles: Bool = true, developerAndCaches: Bool = true) {
        self.systemAndProtected = systemAndProtected
        self.appBundles = appBundles
        self.developerAndCaches = developerAndCaches
    }

    public static let none = DuplicateExclusions(systemAndProtected: false, appBundles: false, developerAndCaches: false)

    public var excludedCount: Int {
        [systemAndProtected, appBundles, developerAndCaches].filter { $0 }.count
    }
}

/// Finds files with the same contents in a scanned tree: same size, then the same first and last
/// 64 KB, then the same SHA-256. Skips empty files, symlinks and extra hard links to one inode.
/// The hashing steps run on several threads at once.
public struct DuplicateFinder: Sendable {
    public enum Filter: String, CaseIterable, Sendable { case all, photosAndVideos }

    public var filter: Filter
    /// Files smaller than this are ignored.
    public var minimumSize: Int64
    /// Bytes read from each end for the quick check.
    public var edgeBytes: Int
    public var exclusions: DuplicateExclusions
    /// The home folder, for the ~/Library exclusion.
    public var homeDirectory: String
    /// How many files are hashed at the same time.
    public var workerCount: Int

    public init(filter: Filter = .all, minimumSize: Int64 = DuplicateFinder.defaultMinimumSize, edgeBytes: Int = 64 * 1024,
                exclusions: DuplicateExclusions = DuplicateExclusions(), homeDirectory: String = NSHomeDirectory(),
                workerCount: Int = DuplicateFinder.defaultWorkerCount) {
        self.filter = filter
        self.minimumSize = max(1, minimumSize)
        self.edgeBytes = edgeBytes
        self.exclusions = exclusions
        self.homeDirectory = DuplicateFinder.clean(homeDirectory)
        self.workerCount = max(1, workerCount)
    }

    /// 100 KB: smaller files rarely free useful space, and there are huge numbers of them.
    public static let defaultMinimumSize: Int64 = 100 * 1024

    public static var defaultWorkerCount: Int {
        min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
    }

    public static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "raw", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf",
        "mov", "mp4", "m4v", "avi", "mkv", "hevc", "3gp", "mts", "m2ts", "webm",
    ]

    public static let bundleExtensions: Set<String> = [
        "app", "framework", "bundle", "kext", "plugin", "xpc", "appex", "xcodeproj", "xcworkspace", "playground",
        "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "fcpbundle", "rtfd", "pages", "numbers", "key",
    ]

    public static let developerAndCacheNames: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", "DerivedData", ".build", "Pods", ".venv", "venv", "__pycache__",
        ".gradle", ".cargo", "target", "Caches", "Cache", ".cache", "CachedData",
    ]

    /// Top-level system folders skipped when "system and protected" is on.
    static let systemFolders = ["/System", "/usr", "/bin", "/sbin", "/Library", "/private", "/Applications", "/opt"]
    /// Where other drives are mounted. The folder itself is skipped when it is below a searched
    /// folder, but drives and folders inside it are not system paths, so searching an external
    /// drive finds duplicates in its subfolders too.
    static let volumesFolder = "/Volumes"
    /// Where the Data volume appears. On a startup disk scan its firmlink twins are skipped by the
    /// scanner, but when /System is scanned directly, user files can live here, so it is searched.
    static let dataVolume = "/System/Volumes/Data"

    /// Searches the files under `root`. `isCancelled` is checked between files and while reading.
    public func find(in root: FileNode,
                     progress: ((DuplicateProgress) -> Void)? = nil,
                     isCancelled: @escaping () -> Bool = { false },
                     isProtected: ((String) -> Bool)? = nil) -> DuplicateReport {
        find(in: [root], progress: progress, isCancelled: isCancelled, isProtected: isProtected)
    }

    /// Searches the files under one or more folders of the same scan. A folder inside another
    /// chosen folder is searched only once. `isProtected` says whether a path is covered as a
    /// whole by a protected safety rule; it is only used when `exclusions.systemAndProtected` is on.
    public func find(in roots: [FileNode],
                     progress: ((DuplicateProgress) -> Void)? = nil,
                     isCancelled: @escaping () -> Bool = { false },
                     isProtected: ((String) -> Bool)? = nil) -> DuplicateReport {
        var report = DuplicateReport()
        let topRoots = DuplicateFinder.withoutNested(roots)

        // 1. Candidates by size, one name per inode.
        var phaseStart = Date()
        progress?(DuplicateProgress(phase: .grouping, done: 0, total: 0, phaseStartedAt: phaseStart))
        var bySize: [Int64: [FileNode]] = [:]
        var seenInodes = Set<InodeKey>()
        var stack: [(node: FileNode, isRoot: Bool)] = topRoots.map { ($0, true) }
        while let (node, isRoot) = stack.popLast() {
            if isCancelled() { report.cancelled = true; return report }
            switch node.kind {
            case .directory:
                // A folder the user picked is always searched, even if it would normally be left out.
                if !isRoot && skipsDirectory(node, isProtected: isProtected) { continue }
                for child in node.children { stack.append((child, false)) }
            case .file:
                guard !node.isDuplicateHardLink, node.logicalSize >= minimumSize, node.url.isFileURL else { continue }
                if filter == .photosAndVideos && !DuplicateFinder.mediaExtensions.contains(node.url.pathExtension.lowercased()) { continue }
                if exclusions.systemAndProtected, let isProtected, isProtected(node.url.path) { continue }
                guard seenInodes.insert(InodeKey(device: node.deviceID, inode: node.inode)).inserted else { continue }
                bySize[node.logicalSize, default: []].append(node)
            case .symbolicLink, .other:
                continue
            }
        }
        let sized = bySize.values.filter { $0.count > 1 }.map { $0.sorted { $0.url.path < $1.url.path } }
        report.filesChecked = sized.reduce(0) { $0 + $1.count }

        // 2. Same first and last bytes, several files at a time.
        let partialTotal = report.filesChecked
        let edge = Int64(edgeBytes)
        @Sendable func edgeBytesRead(_ size: Int64) -> Int64 { size <= edge ? size : min(size, edge * 2) }
        let candidates = sized.flatMap { $0 }
        let partialBytes = candidates.reduce(Int64(0)) { $0 + edgeBytesRead($1.logicalSize) }
        let partialStart = Date()
        let partialState = HashState(progress: progress)
        partialState.report(DuplicateProgress(phase: .partialHash, done: 0, total: partialTotal, bytesTotal: partialBytes, phaseStartedAt: partialStart))
        var edgeKeys = [String?](repeating: nil, count: candidates.count)
        edgeKeys.withUnsafeMutableBufferPointer { keys in
            let slots = KeySlots(keys)
            parallelFor(candidates.count) { index in
                if partialState.isCancelled || isCancelled() { partialState.isCancelled = true; return }
                let node = candidates[index]
                let key = edgeHash(node.url.path, size: node.logicalSize)
                partialState.lock.lock()
                slots.buffer[index] = key
                partialState.done += 1
                partialState.bytesDone += edgeBytesRead(node.logicalSize)
                if partialState.done % 16 == 0 {
                    partialState.reportLocked(DuplicateProgress(phase: .partialHash, done: partialState.done, total: partialTotal,
                                                                bytesDone: partialState.bytesDone, bytesTotal: partialBytes, phaseStartedAt: partialStart))
                }
                partialState.lock.unlock()
            }
        }
        if partialState.isCancelled || isCancelled() { report.cancelled = true; return report }

        var byEdge: [String: [FileNode]] = [:]
        for (index, node) in candidates.enumerated() {
            guard let key = edgeKeys[index] else {
                report.unreadable.append(node.url.path)
                continue
            }
            byEdge["\(node.logicalSize):\(key)", default: []].append(node)
        }
        let partialGroups = byEdge.keys.sorted().compactMap { key -> [FileNode]? in
            guard let group = byEdge[key], group.count > 1 else { return nil }
            return group.sorted { $0.url.path < $1.url.path }
        }
        partialState.report(DuplicateProgress(phase: .partialHash, done: partialTotal, total: partialTotal,
                                              bytesDone: partialBytes, bytesTotal: partialBytes, phaseStartedAt: partialStart))

        // 3. Full hash, unless the edges already covered the whole file.
        let fullTotal = partialGroups.reduce(0) { $0 + $1.count }
        let fullBytes = partialGroups.reduce(Int64(0)) { total, group in
            let size = group[0].logicalSize
            // Small files were read in full by the quick check; only one copy is hashed again.
            return total + (size <= edge * 2 ? size : size * Int64(group.count))
        }
        let fullStart = Date()
        let fullState = HashState(progress: progress)
        fullState.report(DuplicateProgress(phase: .fullHash, done: 0, total: fullTotal, bytesTotal: fullBytes, phaseStartedAt: fullStart))

        // Small files: one hash per group. Large files: one hash per file.
        let smallGroups = partialGroups.indices.filter { partialGroups[$0][0].logicalSize <= edge * 2 }
        let largeFiles: [(group: Int, node: FileNode)] = partialGroups.indices
            .filter { partialGroups[$0][0].logicalSize > edge * 2 }
            .flatMap { index in partialGroups[index].map { (group: index, node: $0) } }
        var smallKeys = [String?](repeating: nil, count: partialGroups.count)
        var largeKeys = [String?](repeating: nil, count: largeFiles.count)
        let smallCount = smallGroups.count
        let jobs = smallCount + largeFiles.count
        smallKeys.withUnsafeMutableBufferPointer { smallBuffer in
            largeKeys.withUnsafeMutableBufferPointer { largeBuffer in
                let smallSlots = KeySlots(smallBuffer)
                let largeSlots = KeySlots(largeBuffer)
                parallelFor(jobs) { job in
                    if fullState.isCancelled || isCancelled() { fullState.isCancelled = true; return }
                    if job < smallCount {
                        let index = smallGroups[job]
                        let group = partialGroups[index]
                        let key = fullHash(group[0].url.path, isCancelled: isCancelled)
                        fullState.lock.lock()
                        smallSlots.buffer[index] = key
                        fullState.done += group.count
                        fullState.bytesDone += group[0].logicalSize
                        fullState.reportLocked(DuplicateProgress(phase: .fullHash, done: fullState.done, total: fullTotal,
                                                                 bytesDone: fullState.bytesDone, bytesTotal: fullBytes, phaseStartedAt: fullStart))
                        fullState.lock.unlock()
                    } else {
                        let offset = job - smallCount
                        let item = largeFiles[offset]
                        let key = fullHash(item.node.url.path, isCancelled: isCancelled)
                        fullState.lock.lock()
                        largeSlots.buffer[offset] = key
                        fullState.done += 1
                        fullState.bytesDone += item.node.logicalSize
                        fullState.reportLocked(DuplicateProgress(phase: .fullHash, done: fullState.done, total: fullTotal,
                                                                 bytesDone: fullState.bytesDone, bytesTotal: fullBytes, phaseStartedAt: fullStart))
                        fullState.lock.unlock()
                    }
                }
            }
        }
        if fullState.isCancelled || isCancelled() { report.cancelled = true; return report }

        for index in smallGroups {
            let group = partialGroups[index]
            // nil means the file couldn't be read, or reading stopped because of cancellation (handled above).
            guard let key = smallKeys[index] else { continue }
            if group.count > 1 {
                report.groups.append(DuplicateGroup(
                    id: key, size: group[0].logicalSize,
                    files: group.map { DuplicateFile(path: $0.url.path, size: $0.logicalSize, modificationDate: $0.modificationDate) }))
            }
        }
        var byHash: [String: [FileNode]] = [:]
        for (offset, item) in largeFiles.enumerated() {
            guard let key = largeKeys[offset] else {
                report.unreadable.append(item.node.url.path)
                continue
            }
            byHash["\(item.group):\(key)", default: []].append(item.node)
        }
        for key in byHash.keys.sorted() {
            guard let nodes = byHash[key], nodes.count > 1, let first = nodes.first else { continue }
            // The dictionary key is "<group index>:<hash>"; the group id is the hash alone.
            let hash = String(key.split(separator: ":", maxSplits: 1)[1])
            report.groups.append(DuplicateGroup(
                id: hash, size: first.logicalSize,
                files: nodes.map { DuplicateFile(path: $0.url.path, size: $0.logicalSize, modificationDate: $0.modificationDate) }))
        }
        report.unreadable.sort()
        progress?(DuplicateProgress(phase: .fullHash, done: fullTotal, total: fullTotal,
                                    bytesDone: fullBytes, bytesTotal: fullBytes, phaseStartedAt: fullStart))
        report.groups.sort { $0.wastedBytes != $1.wastedBytes ? $0.wastedBytes > $1.wastedBytes : $0.id < $1.id }
        return report
    }

    // MARK: Exclusions

    /// Whether a folder below a searched folder is left out.
    func skipsDirectory(_ node: FileNode, isProtected: ((String) -> Bool)?) -> Bool {
        let path = DuplicateFinder.clean(node.url.path)
        if exclusions.systemAndProtected {
            if DuplicateFinder.isVolumesFolder(path) { return true }
            if DuplicateFinder.isSystemPath(path, home: homeDirectory) { return true }
            if let isProtected, isProtected(path), !DuplicateFinder.isDataVolumeCorridor(path) { return true }
        }
        if exclusions.appBundles, DuplicateFinder.bundleExtensions.contains(node.url.pathExtension.lowercased()) { return true }
        if exclusions.developerAndCaches, DuplicateFinder.developerAndCacheNames.contains(node.name) { return true }
        return false
    }

    /// /System, /usr and the like, and ~/Library. /System itself is entered so that
    /// /System/Volumes/Data can be reached, but everything else inside /System is skipped.
    static func isSystemPath(_ path: String, home: String) -> Bool {
        if isDataVolumeCorridor(path) { return false }
        if isInside(path, dataVolume) {
            // Inside the Data volume, judge by the path as it appears at the top of the disk.
            let mapped = String(path.dropFirst(dataVolume.count))
            return mapped.isEmpty ? false : isSystemPath(mapped, home: home)
        }
        for folder in systemFolders where isInside(path, folder) { return true }
        if home.count > 1 {
            if isInside(path, home + "/Library") { return true }
            if isInside(path, dataVolume + home + "/Library") { return true }
        }
        return false
    }

    /// /Volumes, or its twin /System/Volumes/Data/Volumes.
    static func isVolumesFolder(_ path: String) -> Bool {
        path == volumesFolder || path == dataVolume + volumesFolder
    }

    /// /System, /System/Volumes and /System/Volumes/Data: folders on the way to the Data volume.
    static func isDataVolumeCorridor(_ path: String) -> Bool {
        path == "/System" || path == "/System/Volumes" || path == dataVolume
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    static func clean(_ path: String) -> String {
        var out = path
        while out.count > 1 && out.hasSuffix("/") { out.removeLast() }
        return out
    }

    /// Drops folders that are inside another folder in the list, and repeats.
    static func withoutNested(_ roots: [FileNode]) -> [FileNode] {
        var unique: [FileNode] = []
        var seen = Set<String>()
        for root in roots where seen.insert(root.id).inserted { unique.append(root) }
        let paths = unique.map { clean($0.id) }
        return unique.enumerated().filter { index, _ in
            let path = paths[index]
            return !paths.enumerated().contains { other, otherPath in
                other != index && otherPath != path && isInside(path, otherPath)
            }
        }.map(\.element)
    }

    // MARK: Parallel work

    private final class HashState: @unchecked Sendable {
        let lock = NSLock()
        var done = 0
        var bytesDone: Int64 = 0
        private var cancelledFlag = false
        private let progress: ((DuplicateProgress) -> Void)?

        init(progress: ((DuplicateProgress) -> Void)?) { self.progress = progress }

        var isCancelled: Bool {
            get { lock.lock(); defer { lock.unlock() }; return cancelledFlag }
            set { lock.lock(); cancelledFlag = newValue; lock.unlock() }
        }

        func report(_ value: DuplicateProgress) {
            lock.lock(); defer { lock.unlock() }
            reportLocked(value)
        }

        /// Reports while holding the lock, so progress arrives in order and never goes backwards.
        func reportLocked(_ value: DuplicateProgress) {
            progress?(value)
        }
    }

    /// Lets worker threads write their own slot of a results array. Each index is written by one
    /// worker only, and read after all workers finish.
    private struct KeySlots: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<String?>
        init(_ buffer: UnsafeMutableBufferPointer<String?>) { self.buffer = buffer }
    }

    private func parallelFor(_ count: Int, _ body: @escaping @Sendable (Int) -> Void) {
        guard count > 0 else { return }
        let workers = min(workerCount, count)
        if workers <= 1 {
            for index in 0..<count { body(index) }
            return
        }
        // A fixed number of workers (at most 8) take the next file from a shared counter.
        let next = NextIndex()
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while true {
                let index = next.take(limit: count)
                guard index < count else { return }
                body(index)
            }
        }
    }

    private final class NextIndex: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func take(limit: Int) -> Int {
            lock.lock(); defer { lock.unlock() }
            defer { value += 1 }
            return min(value, limit)
        }
    }


    // MARK: Selecting copies

    /// The copy to keep under `rule`. Ties go to the shorter, then alphabetically first, path.
    public static func keeper(in group: DuplicateGroup, rule: DuplicateKeepRule) -> DuplicateFile? {
        func tieBreak(_ a: DuplicateFile, _ b: DuplicateFile) -> Bool {
            a.path.count != b.path.count ? a.path.count < b.path.count : a.path < b.path
        }
        switch rule {
        case .oldest:
            return group.files.min { a, b in
                let da = a.modificationDate ?? .distantFuture, db = b.modificationDate ?? .distantFuture
                return da != db ? da < db : tieBreak(a, b)
            }
        case .newest:
            return group.files.min { a, b in
                let da = a.modificationDate ?? .distantPast, db = b.modificationDate ?? .distantPast
                return da != db ? da > db : tieBreak(a, b)
            }
        case .shortestPath:
            return group.files.min(by: tieBreak)
        }
    }

    /// Paths to remove so one copy per group stays: everything but the keeper, never anything
    /// `isProtected` says to leave alone. A group where the keeper would be the only safe copy
    /// still keeps at least one file.
    public static func autoSelect(_ groups: [DuplicateGroup], rule: DuplicateKeepRule,
                                  isProtected: (String) -> Bool = { _ in false }) -> Set<String> {
        var selected = Set<String>()
        for group in groups {
            guard let keep = keeper(in: group, rule: rule) else { continue }
            for file in group.files where file.path != keep.path && !isProtected(file.path) {
                selected.insert(file.path)
            }
        }
        return selected
    }

    /// Bytes freed by removing `selected`, counting only files that have another copy left.
    public static func bytes(of selected: Set<String>, in groups: [DuplicateGroup]) -> Int64 {
        groups.reduce(0) { total, group in
            let chosen = group.files.filter { selected.contains($0.path) }.count
            return total + group.size * Int64(min(chosen, group.files.count - 1))
        }
    }

    // MARK: Hashing

    private struct InodeKey: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    /// SHA-256 of the size and the first and last `edgeBytes` (the whole file when it's small).
    func edgeHash(_ path: String, size: Int64) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = ContentHasher()
        hasher.update(Data(String(size).utf8))
        do {
            let head = try handle.read(upToCount: edgeBytes) ?? Data()
            hasher.update(head)
            if size > Int64(edgeBytes) {
                let tailStart = max(Int64(edgeBytes), size - Int64(edgeBytes))
                try handle.seek(toOffset: UInt64(tailStart))
                hasher.update(try handle.read(upToCount: edgeBytes) ?? Data())
            }
        } catch {
            return nil
        }
        return hasher.finalizeHex()
    }

    /// SHA-256 of the whole file, read 1 MB at a time.
    func fullHash(_ path: String, isCancelled: () -> Bool) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = ContentHasher()
        do {
            while true {
                if isCancelled() { return nil }
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
                hasher.update(chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalizeHex()
    }
}
