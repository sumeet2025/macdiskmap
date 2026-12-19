import Foundation

/// Scans a folder or volume into a `FileNode` tree.
///
/// - Uses `lstat`/`readdir`, so symbolic links are never followed (a symlink is a leaf with its own small size).
/// - Hard-linked files are counted once in allocated totals.
/// - Directory listings run in parallel on a fixed pool of worker threads on a dedicated dispatch queue.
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
        // The blocking POSIX directory listings run on a dedicated GCD queue, not on Swift's
        // cooperative thread pool. With one worker per core, blocking workers would otherwise
        // occupy every cooperative thread and starve the tasks that deliver progress to the UI.
        // Cancelling the calling task must also wake workers that are waiting for directories,
        // otherwise they would stay blocked and the scan would never return.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                Self.runWorkers(count: workers, state: state, rootNode: rootNode) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            try Task.checkCancellation()
        } onCancel: {
            state.cancel()
        }

        return ScanResult(
            root: rootNode,
            progress: state.snapshotProgress(),
            duration: Date().timeIntervalSince(start),
            unreadablePaths: state.unreadablePaths,
            permissionDeniedCount: state.permissionDeniedCount
        )
    }

    /// Collects the first error thrown by any worker.
    private final class WorkerOutcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Error?

        var error: Error? {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        func record(_ error: Error) {
            lock.lock(); defer { lock.unlock() }
            // Prefer a real failure over the cancellation it may have triggered.
            if stored == nil || stored is CancellationError { stored = error }
        }
    }

    /// Queue for the blocking directory-listing workers.
    static let workerQueue = DispatchQueue(
        label: "com.appfarm33.macdiskmap.scanner",
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Starts `count` workers on `workerQueue` and calls `completion` once all of them have
    /// finished (and the tree's totals have been computed), without blocking any thread while waiting.
    private static func runWorkers(
        count: Int,
        state: ScanState,
        rootNode: FileNode,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        let outcome = WorkerOutcome()
        let group = DispatchGroup()
        for _ in 0..<count {
            workerQueue.async(group: group) {
                do {
                    try worker(state: state)
                } catch {
                    state.cancel()
                    outcome.record(error)
                }
            }
        }
        group.notify(queue: workerQueue) {
            if state.isCancelled {
                completion(outcome.error ?? CancellationError())
                return
            }
            if let error = outcome.error {
                completion(error)
                return
            }
            // Totalling the tree touches every node, so keep it off the caller's thread too.
            rootNode.aggregate()
            completion(nil)
        }
    }

    static func displayName(forRootPath path: String) -> String {
        if path == "/" { return "/" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    private static func worker(state: ScanState) throws {
        while let directory = state.nextDirectory() {
            if state.isCancelled { throw CancellationError() }
            try scanDirectory(directory, state: state)
            state.finishDirectory()
        }
        if state.isCancelled { throw CancellationError() }
    }

    /// How many directory entries to list between mid-directory progress flushes.
    static let progressFlushInterval = 256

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

        var entriesSeen = 0
        for name in names {
            entriesSeen += 1
            // Checking cancellation takes the shared lock, so only check every 64 entries.
            if entriesSeen % 64 == 1, state.isCancelled { throw CancellationError() }

            // Report partway through a very large flat folder (for example a phone backup's
            // thumbnail cache on a slow external drive), so the counters keep climbing
            // instead of freezing until the whole folder has been listed.
            if entriesSeen % Self.progressFlushInterval == 0 {
                state.noteEntries(files: files, logical: logical, allocated: allocated, currentPath: path)
                files = 0
                logical = 0
                allocated = 0
            }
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

/// Shared scan bookkeeping. All access is guarded by `condition`.
final class ScanState: @unchecked Sendable {
    let options: ScanOptions
    let rootDevice: UInt64
    private let progressHandler: (@Sendable (ScanProgress) -> Void)?

    /// Guards all mutable state; waiting workers block on it.
    private let condition = NSCondition()
    private var queue: [FileNode] = []
    /// Directories queued or being scanned.
    private var outstanding = 0
    private var cancelled = false

    private var progress = ScanProgress()
    private var lastReport = Date.distantPast
    private var reportedItems = false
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
        condition.lock(); defer { condition.unlock() }
        return cancelled
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    func enqueue(_ directory: FileNode) {
        condition.lock()
        outstanding += 1
        queue.append(directory)
        condition.signal()
        condition.unlock()
    }

    /// Returns the next directory to scan, or nil when the scan is complete or cancelled.
    /// Blocks the calling worker thread (on the scanner's own GCD queue) while other workers
    /// are still listing directories that may add more work.
    func nextDirectory() -> FileNode? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if cancelled || outstanding == 0 { return nil }
            if let directory = queue.popLast() { return directory }
            // Work is in flight elsewhere; wait for it to queue more directories or finish.
            condition.wait()
        }
    }

    /// Marks one queued directory as fully listed.
    func finishDirectory() {
        condition.lock()
        outstanding -= 1
        if outstanding == 0 { condition.broadcast() }
        let report = progressIfDue(force: outstanding == 0)
        condition.unlock()
        if let report { progressHandler?(report) }
    }

    /// Returns true if this inode was already counted (i.e. this is a duplicate hard link).
    func markHardLinkSeen(device: UInt64, inode: UInt64) -> Bool {
        condition.lock(); defer { condition.unlock() }
        let (inserted, _) = hardLinks.insert(InodeKey(device: device, inode: inode))
        return !inserted
    }

    func noteUnreadable(path: String, permission: Bool) {
        condition.lock(); defer { condition.unlock() }
        progress.unreadableItems += 1
        if permission { permissionDeniedCount += 1 }
        if unreadablePaths.count < Self.maxRecordedUnreadablePaths {
            unreadablePaths.append(path)
        }
    }

    /// Adds counted entries to the progress. When `currentPath` is given (a mid-directory
    /// flush), it becomes the path shown as being scanned, without counting a directory.
    func noteEntries(files: Int, logical: Int64, allocated: Int64, currentPath: String? = nil) {
        condition.lock()
        progress.filesScanned += files
        progress.logicalBytes += logical
        progress.allocatedBytes += allocated
        if let currentPath { progress.currentPath = currentPath }
        // Report as soon as the first entries are counted, so the UI shows items and bytes
        // right away even when listing one directory takes a long time.
        let firstItems = !reportedItems && (progress.filesScanned > 0 || progress.logicalBytes > 0 || progress.allocatedBytes > 0)
        if firstItems { reportedItems = true }
        let report = progressIfDue(force: firstItems)
        condition.unlock()
        if let report { progressHandler?(report) }
    }

    func noteDirectoryScanned(path: String) {
        condition.lock()
        progress.directoriesScanned += 1
        progress.currentPath = path
        let report = progressIfDue(force: false)
        condition.unlock()
        if let report { progressHandler?(report) }
    }

    func snapshotProgress() -> ScanProgress {
        condition.lock(); defer { condition.unlock() }
        return progress
    }

    /// Caller holds `condition`.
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
