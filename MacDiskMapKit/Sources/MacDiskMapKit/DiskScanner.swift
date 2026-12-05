import Foundation

/// Scans a folder or volume into a `FileNode` tree.
///
/// - Uses `lstat`/`readdir`, so symbolic links are never followed (a symlink is a leaf with its own small size).
/// - Hard-linked files are counted once in allocated totals.
/// - Directory listings run in parallel on a fixed pool of worker tasks.
public struct DiskScanner: Sendable {
    public init() {}

    public enum ScanError: Error, LocalizedError, Equatable {
        case rootNotFound(String)
        case rootUnreadable(String, reason: String)
        case rootNotDirectory(String)

        public var errorDescription: String? {
            switch self {
            case .rootNotFound(let path): return "“\(path)” doesn't exist."
            case .rootUnreadable(let path, let reason): return "Can't read “\(path)”: \(reason)."
            case .rootNotDirectory(let path): return "“\(path)” isn't a folder."
            }
        }
    }

    /// Scans `root`. Cancelling the calling task cancels the scan and throws `CancellationError`.
    /// `progress` is called at most a few times per second, from a background task.
    public func scan(
        root: URL,
        options: ScanOptions = ScanOptions(),
        progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) async throws -> ScanResult {
        let rootPath = root.standardizedFileURL.path
        let (status, info) = POSIX.lstatPath(rootPath)
        if status != 0 {
            let code = POSIX.currentErrno
            if code == ENOENT { throw ScanError.rootNotFound(rootPath) }
            throw ScanError.rootUnreadable(rootPath, reason: POSIX.errorDescription(code))
        }
        let kind = POSIX.kind(of: info.st_mode)
        var rootInfo = info
        if kind == .symbolicLink {
            // A chosen folder that is itself a symlink: scan what it points to.
            let (targetStatus, targetInfo) = POSIX.statPath(rootPath)
            guard targetStatus == 0, POSIX.kind(of: targetInfo.st_mode) == .directory else {
                throw ScanError.rootNotDirectory(rootPath)
            }
            rootInfo = targetInfo
        } else if kind != .directory {
            throw ScanError.rootNotDirectory(rootPath)
        }

        let state = ScanState(options: options, rootDevice: POSIX.deviceID(rootInfo), progressHandler: progress)
        if options.skipFirmlinkTwins {
            state.excludedTwins = Firmlinks.exclusions(forRoot: rootPath, twins: Firmlinks.loadTwinPaths())
        }

        let rootNode = FileNode(
            url: URL(fileURLWithPath: rootPath, isDirectory: true),
            name: Self.displayName(forRootPath: rootPath),
            kind: .directory,
            deviceID: POSIX.deviceID(rootInfo),
            inode: UInt64(truncatingIfNeeded: rootInfo.st_ino)
        )
        rootNode.ownAllocatedSize = POSIX.allocatedBytes(rootInfo)
        rootNode.modificationDate = POSIX.modificationDate(rootInfo)
        state.enqueue(rootNode)
        let start = Date()

        let workers = max(1, options.maxConcurrentDirectories)
        // Cancelling the calling task must also wake workers that are waiting for directories,
        // otherwise they would stay suspended and the task group would never finish.
        try await withTaskCancellationHandler {
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for _ in 0..<workers {
                        group.addTask {
                            try await Self.worker(state: state)
                        }
                    }
                    try await group.waitForAll()
                }
            } catch {
                state.cancel()
                throw error
            }
            try Task.checkCancellation()
        } onCancel: {
            state.cancel()
        }

        rootNode.aggregate()
        return ScanResult(
            root: rootNode,
            progress: state.snapshotProgress(),
            duration: Date().timeIntervalSince(start),
            unreadablePaths: state.unreadablePaths,
            permissionDeniedCount: state.permissionDeniedCount
        )
    }

    static func displayName(forRootPath path: String) -> String {
        if path == "/" { return "/" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    private static func worker(state: ScanState) async throws {
        while let directory = await state.nextDirectory() {
            if Task.isCancelled {
                state.cancel()
                throw CancellationError()
            }
            try scanDirectory(directory, state: state)
            state.finishDirectory()
        }
        if state.isCancelled { throw CancellationError() }
    }

    /// Lists one directory and creates nodes for its entries. Subdirectories are queued for workers.
    static func scanDirectory(_ directory: FileNode, state: ScanState) throws {
        if state.isCancelled { throw CancellationError() }
        let path = directory.url.path

        let names: [String]
        switch POSIX.directoryEntryNames(path) {
        case .success(let list):
            names = list
        case .failure(let code):
            directory.isReadable = false
            state.noteUnreadable(path: path, permission: code.isPermission)
            state.noteDirectoryScanned(path: path)
            return
        }

        var files = 0
        var logical: Int64 = 0
        var allocated: Int64 = 0
        var unreadable: [(String, Bool)] = []
        var subdirectories: [FileNode] = []

        for name in names {
            if state.isCancelled { throw CancellationError() }
            if state.options.ignore.matches(name) { continue }
            let childURL = directory.url.appendingPathComponent(name)
            let childPath = childURL.path
            let (status, info) = POSIX.lstatPath(childPath)
            if status != 0 {
                let code = POSIX.currentErrno
                let node = FileNode(url: childURL, name: name, kind: .other, deviceID: 0, inode: 0)
                node.isReadable = false
                directory.append(child: node)
                unreadable.append((childPath, code.isPermissionErrno))
                continue
            }

            let kind = POSIX.kind(of: info.st_mode)
            let node = FileNode(
                url: childURL,
                name: name,
                kind: kind,
                deviceID: POSIX.deviceID(info),
                inode: UInt64(truncatingIfNeeded: info.st_ino)
            )
            node.modificationDate = POSIX.modificationDate(info)
            let ownAllocated = POSIX.allocatedBytes(info)
            node.ownAllocatedSize = ownAllocated

            switch kind {
            case .directory:
                // A directory's own "logical" size is metadata, not content; leave it at 0.
                allocated += ownAllocated
                // Any directory on a different device than the scan root is a mount point of another
                // volume (external drives, disk images, cloud-storage/FUSE mounts, snapshots).
                if MountBoundary.isOtherVolume(
                    childDevice: node.deviceID,
                    rootDevice: state.rootDevice,
                    stayOnOneVolume: state.options.stayOnOneVolume
                ) {
                    node.isSkippedMountPoint = true
                } else if state.excludedTwins.contains(childPath) {
                    node.isSkippedFirmlinkTwin = true
                } else {
                    subdirectories.append(node)
                }
            case .file, .symbolicLink, .other:
                let ownLogical = Int64(info.st_size)
                node.ownLogicalSize = ownLogical
                logical += ownLogical
                if kind == .file {
                    files += 1
                    if info.st_nlink > 1 {
                        if state.markHardLinkSeen(device: node.deviceID, inode: node.inode) {
                            node.isDuplicateHardLink = true
                        }
                    }
                }
                allocated += node.allocatedContribution
            }
            directory.append(child: node)
        }

        for sub in subdirectories {
            state.enqueue(sub)
        }
        for (p, perm) in unreadable {
            state.noteUnreadable(path: p, permission: perm)
        }
        state.noteEntries(files: files, logical: logical, allocated: allocated)
        state.noteDirectoryScanned(path: path)
    }
}

/// Shared scan bookkeeping. All access is guarded by `lock`.
final class ScanState: @unchecked Sendable {
    let options: ScanOptions
    let rootDevice: UInt64
    private let progressHandler: (@Sendable (ScanProgress) -> Void)?

    private let lock = NSLock()
    private var queue: [FileNode] = []
    /// Directories queued or being scanned.
    private var outstanding = 0
    private var waiters: [CheckedContinuation<FileNode?, Never>] = []
    private var cancelled = false

    private var progress = ScanProgress()
    private var lastReport = Date.distantPast
    private var hardLinks = Set<InodeKey>()
    private(set) var unreadablePaths: [String] = []
    private(set) var permissionDeniedCount = 0
    var excludedTwins: Set<String> = []

    static let maxRecordedUnreadablePaths = 200

    struct InodeKey: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    init(options: ScanOptions, rootDevice: UInt64, progressHandler: (@Sendable (ScanProgress) -> Void)?) {
        self.options = options
        self.rootDevice = rootDevice
        self.progressHandler = progressHandler
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume(returning: nil) }
    }

    func enqueue(_ directory: FileNode) {
        lock.lock()
        outstanding += 1
        if let waiter = waiters.first {
            waiters.removeFirst()
            lock.unlock()
            waiter.resume(returning: directory)
            return
        }
        queue.append(directory)
        lock.unlock()
    }

    /// Returns the next directory to scan, or nil when the scan is complete or cancelled.
    func nextDirectory() async -> FileNode? {
        await withCheckedContinuation { (continuation: CheckedContinuation<FileNode?, Never>) in
            lock.lock()
            if cancelled || outstanding == 0 {
                lock.unlock()
                continuation.resume(returning: nil)
            } else if let directory = queue.popLast() {
                lock.unlock()
                continuation.resume(returning: directory)
            } else {
                // Work is in flight elsewhere; wait for it to queue more directories or finish.
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    /// Marks one queued directory as fully listed.
    func finishDirectory() {
        lock.lock()
        outstanding -= 1
        var toResume: [CheckedContinuation<FileNode?, Never>] = []
        if outstanding == 0 {
            toResume = waiters
            waiters.removeAll()
        }
        let report = progressIfDue(force: outstanding == 0)
        lock.unlock()
        for waiter in toResume { waiter.resume(returning: nil) }
        if let report { progressHandler?(report) }
    }

    /// Returns true if this inode was already counted (i.e. this is a duplicate hard link).
    func markHardLinkSeen(device: UInt64, inode: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let (inserted, _) = hardLinks.insert(InodeKey(device: device, inode: inode))
        return !inserted
    }

    func noteUnreadable(path: String, permission: Bool) {
        lock.lock(); defer { lock.unlock() }
        progress.unreadableItems += 1
        if permission { permissionDeniedCount += 1 }
        if unreadablePaths.count < Self.maxRecordedUnreadablePaths {
            unreadablePaths.append(path)
        }
    }

    func noteEntries(files: Int, logical: Int64, allocated: Int64) {
        lock.lock()
        progress.filesScanned += files
        progress.logicalBytes += logical
        progress.allocatedBytes += allocated
        lock.unlock()
    }

    func noteDirectoryScanned(path: String) {
        lock.lock()
        progress.directoriesScanned += 1
        progress.currentPath = path
        let report = progressIfDue(force: false)
        lock.unlock()
        if let report { progressHandler?(report) }
    }

    func snapshotProgress() -> ScanProgress {
        lock.lock(); defer { lock.unlock() }
        return progress
    }

    /// Caller holds `lock`.
    private func progressIfDue(force: Bool) -> ScanProgress? {
        guard progressHandler != nil else { return nil }
        let now = Date()
        if force || now.timeIntervalSince(lastReport) >= 0.15 {
            lastReport = now
            return progress
        }
        return nil
    }
}
