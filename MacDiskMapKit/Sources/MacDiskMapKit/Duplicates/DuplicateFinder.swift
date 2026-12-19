import Foundation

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

/// Finds files with the same contents in a scanned tree: same size, then the same first and last
/// 64 KB, then the same SHA-256. Skips empty files, symlinks and extra hard links to one inode.
public struct DuplicateFinder: Sendable {
    public enum Filter: String, CaseIterable, Sendable { case all, photosAndVideos }

    public var filter: Filter
    /// Files smaller than this are ignored.
    public var minimumSize: Int64
    /// Bytes read from each end for the quick check.
    public var edgeBytes: Int

    public init(filter: Filter = .all, minimumSize: Int64 = 1, edgeBytes: Int = 64 * 1024) {
        self.filter = filter
        self.minimumSize = max(1, minimumSize)
        self.edgeBytes = edgeBytes
    }

    public static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "raw", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf",
        "mov", "mp4", "m4v", "avi", "mkv", "hevc", "3gp", "mts", "m2ts", "webm",
    ]

    /// Searches the files under `root`. `isCancelled` is checked between files and while reading.
    public func find(in root: FileNode,
                     progress: ((DuplicateProgress) -> Void)? = nil,
                     isCancelled: () -> Bool = { false }) -> DuplicateReport {
        var report = DuplicateReport()

        // 1. Candidates by size, one name per inode.
        var phaseStart = Date()
        progress?(DuplicateProgress(phase: .grouping, done: 0, total: 0, phaseStartedAt: phaseStart))
        var bySize: [Int64: [FileNode]] = [:]
        var seenInodes = Set<InodeKey>()
        var stack = [root]
        while let node = stack.popLast() {
            if isCancelled() { report.cancelled = true; return report }
            switch node.kind {
            case .directory:
                stack.append(contentsOf: node.children)
            case .file:
                guard !node.isDuplicateHardLink, node.logicalSize >= minimumSize, node.url.isFileURL else { continue }
                if filter == .photosAndVideos && !DuplicateFinder.mediaExtensions.contains(node.url.pathExtension.lowercased()) { continue }
                guard seenInodes.insert(InodeKey(device: node.deviceID, inode: node.inode)).inserted else { continue }
                bySize[node.logicalSize, default: []].append(node)
            case .symbolicLink, .other:
                continue
            }
        }
        let sized = bySize.values.filter { $0.count > 1 }
        report.filesChecked = sized.reduce(0) { $0 + $1.count }

        // 2. Same first and last bytes.
        var partialGroups: [[FileNode]] = []
        var done = 0
        let partialTotal = report.filesChecked
        let edge = Int64(edgeBytes)
        func edgeBytesRead(_ size: Int64) -> Int64 { size <= edge ? size : min(size, edge * 2) }
        let partialBytes = sized.reduce(Int64(0)) { $0 + $1.reduce(Int64(0)) { $0 + edgeBytesRead($1.logicalSize) } }
        var partialBytesDone: Int64 = 0
        phaseStart = Date()
        progress?(DuplicateProgress(phase: .partialHash, done: 0, total: partialTotal, bytesTotal: partialBytes, phaseStartedAt: phaseStart))
        for group in sized {
            var byEdge: [String: [FileNode]] = [:]
            for node in group {
                if isCancelled() { report.cancelled = true; return report }
                done += 1
                partialBytesDone += edgeBytesRead(node.logicalSize)
                if done % 16 == 0 {
                    progress?(DuplicateProgress(phase: .partialHash, done: done, total: partialTotal,
                                                bytesDone: partialBytesDone, bytesTotal: partialBytes, phaseStartedAt: phaseStart))
                }
                guard let key = edgeHash(node.url.path, size: node.logicalSize) else {
                    report.unreadable.append(node.url.path)
                    continue
                }
                byEdge[key, default: []].append(node)
            }
            partialGroups += byEdge.values.filter { $0.count > 1 }
        }

        // 3. Full hash, unless the edges already covered the whole file.
        let fullTotal = partialGroups.reduce(0) { $0 + $1.count }
        let fullBytes = partialGroups.reduce(Int64(0)) { total, group in
            let size = group[0].logicalSize
            // Small files were read in full by the quick check; only one copy is hashed again.
            return total + (size <= edge * 2 ? size : size * Int64(group.count))
        }
        var fullBytesDone: Int64 = 0
        done = 0
        phaseStart = Date()
        progress?(DuplicateProgress(phase: .fullHash, done: 0, total: fullTotal, bytesTotal: fullBytes, phaseStartedAt: phaseStart))
        for group in partialGroups {
            let size = group[0].logicalSize
            var byHash: [String: [FileNode]] = [:]
            if size <= Int64(edgeBytes) * 2 {
                // The quick check read every byte, so these are already identical.
                if let key = fullHash(group[0].url.path, isCancelled: isCancelled) {
                    byHash[key] = group
                } else if isCancelled() {
                    report.cancelled = true
                    return report
                }
                done += group.count
                fullBytesDone += size
            } else {
                for node in group {
                    if isCancelled() { report.cancelled = true; return report }
                    if let key = fullHash(node.url.path, isCancelled: isCancelled) {
                        byHash[key, default: []].append(node)
                    } else {
                        if isCancelled() { report.cancelled = true; return report }
                        report.unreadable.append(node.url.path)
                    }
                    done += 1
                    fullBytesDone += size
                    progress?(DuplicateProgress(phase: .fullHash, done: done, total: fullTotal,
                                                bytesDone: fullBytesDone, bytesTotal: fullBytes, phaseStartedAt: phaseStart))
                }
            }
            for (hash, nodes) in byHash where nodes.count > 1 {
                report.groups.append(DuplicateGroup(
                    id: hash,
                    size: size,
                    files: nodes.map { DuplicateFile(path: $0.url.path, size: $0.logicalSize, modificationDate: $0.modificationDate) }))
            }
        }
        progress?(DuplicateProgress(phase: .fullHash, done: fullTotal, total: fullTotal,
                                    bytesDone: fullBytes, bytesTotal: fullBytes, phaseStartedAt: phaseStart))
        report.groups.sort { $0.wastedBytes != $1.wastedBytes ? $0.wastedBytes > $1.wastedBytes : $0.id < $1.id }
        return report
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
