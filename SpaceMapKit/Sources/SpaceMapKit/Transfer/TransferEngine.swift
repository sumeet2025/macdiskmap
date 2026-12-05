import Foundation

/// One side of a transfer: the Mac's disk, or a phone's storage.
///
/// Blocking: an engine run happens on a background thread (for a phone, inside the connection's
/// queue, because MTP allows one transaction at a time).
public protocol TransferEndpoint: AnyObject {
    var isLocal: Bool { get }

    /// A file on this endpoint's own disk that can be read directly (nil for a phone).
    func localURL(for entry: TransferEntry) -> URL?
    /// Where to stage a file that has to be fetched first. On the Mac it is beside the destination,
    /// so finishing is a rename on the same volume.
    func stagingURL(forRelativePath path: String) throws -> URL
    /// Copies a file from this endpoint into the local file `destination`.
    func fetch(_ entry: TransferEntry, to destination: URL, progress: (Int64) -> Void, isCancelled: () -> Bool) throws

    /// Makes a folder (and any missing parents). `existing` is what the scan saw there, if anything.
    func ensureFolder(_ relativePath: String, existing: TransferEntry?) throws
    /// Remembers a folder the scan already found on this endpoint (a phone needs its handle).
    func noteExistingFolder(_ relativePath: String, side: CompareSide)
    /// A path next to `relativePath` that nothing uses yet ("name copy.ext").
    func uniqueRelativePath(for relativePath: String) throws -> String

    /// Puts the local file `source` at `relativePath`, replacing `replacing` if given (the old file
    /// goes to the Trash on the Mac and is deleted on a phone). With `consume`, `source` is a staging
    /// file the endpoint may move instead of copy. Returns the size of what ended up there.
    func store(from source: URL, consume: Bool, relativePath: String, size: Int64, modified: Date?,
               replacing: TransferEntry?, progress: (Int64) -> Void, isCancelled: () -> Bool) throws -> Int64

    /// Removes an item: to the Trash on the Mac; permanently on a phone.
    func remove(_ entry: TransferEntry) throws
    /// Removes a folder only if nothing is left in it.
    func removeFolderIfEmpty(_ entry: TransferEntry) throws -> Bool
}

public enum TransferError: Error, LocalizedError, Equatable, Sendable {
    case changedSinceScan(String)
    case sizeMismatch(path: String, expected: Int64, actual: Int64)
    case unsupported(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .changedSinceScan(let path):
            return "“\(path)” has changed since the comparison. Compare again, then retry."
        case .sizeMismatch(let path, let expected, let actual):
            return "“\(path)” came out as \(actual) bytes instead of \(expected), so nothing was removed from the source."
        case .unsupported(let what): return what
        case .failed(let what): return what
        }
    }
}

public struct TransferProgress: Sendable, Equatable {
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    public var filesDone: Int = 0
    public var filesTotal: Int = 0
    public var currentPath: String = ""

    public init() {}

    /// 0...1 by bytes, falling back to files when only empty files are moving.
    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        if filesTotal > 0 { return min(1, Double(filesDone) / Double(filesTotal)) }
        return 0
    }
}

public struct TransferFailure: Identifiable, Sendable, Equatable {
    public var id: String { relativePath }
    public let relativePath: String
    public let message: String

    public init(relativePath: String, message: String) {
        self.relativePath = relativePath
        self.message = message
    }
}

public struct TransferReport: Sendable, Equatable {
    /// Files and folders created on the target.
    public var created = 0
    /// Files whose copy was verified.
    public var filesCopied = 0
    /// Source items removed after a verified copy (moves).
    public var sourceRemoved = 0
    public var bytesCopied: Int64 = 0
    public var skipped: [String] = []
    public var failures: [TransferFailure] = []
    public var cancelled = false
    /// Destination paths that were actually written (after Keep Both renaming).
    public var writtenPaths: [String] = []
    /// Source paths removed after a verified move.
    public var removedSourcePaths: [String] = []

    public init() {}

    public var succeeded: Bool { failures.isEmpty && !cancelled }
}

/// Runs a confirmed `TransferPlan`. Nothing is overwritten or removed that the plan and the chosen
/// conflict resolutions didn't name, and a move removes its source only after the copy has been
/// read back at the right size.
public struct TransferEngine {
    public let kind: TransferKind
    public let source: TransferEndpoint
    public let target: TransferEndpoint
    /// Move a file by renaming it when both sides are on one volume. Tests turn it off to exercise
    /// the copy, verify and Trash path a move between volumes takes.
    public var renameWithinVolume = true

    public init(kind: TransferKind, source: TransferEndpoint, target: TransferEndpoint) {
        self.kind = kind
        self.source = source
        self.target = target
    }

    /// `resolutions` holds the answer for each conflicting item by relative path; a conflict with no
    /// answer is skipped.
    public func run(plan: TransferPlan, resolutions: [String: ConflictResolution],
                    progress: ((TransferProgress) -> Void)? = nil,
                    isCancelled: () -> Bool = { false }) -> TransferReport {
        var report = TransferReport()
        var state = TransferProgress()

        func resolution(for item: TransferItem) -> ConflictResolution? {
            item.isConflict ? (resolutions[item.id] ?? .skip) : nil
        }
        // Totals over what will actually move.
        for item in plan.items {
            switch item.action {
            case .copyFile:
                if resolution(for: item) == .skip { continue }
                state.filesTotal += 1
                state.bytesTotal += item.size
            case .removeSourceOnly:
                state.filesTotal += 1
            case .createFolder: break
            }
        }
        progress?(state)

        for (path, side) in plan.targetFolders { target.noteExistingFolder(path, side: side) }

        // Folders that couldn't be made, so what's inside them is skipped rather than misfiled.
        var failedFolders: [String] = []
        // Items whose copy failed or was skipped: their source folders must stay.
        func inFailedFolder(_ path: String) -> Bool {
            failedFolders.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        for item in plan.items {
            if isCancelled() { report.cancelled = true; break }
            let path = item.source.relativePath
            if inFailedFolder(path) {
                report.failures.append(TransferFailure(relativePath: path, message: "Skipped because its folder couldn't be created."))
                continue
            }
            do {
                switch item.action {
                case .createFolder:
                    try target.ensureFolder(path, existing: item.existing)
                    report.created += 1
                    report.writtenPaths.append(path)

                case .removeSourceOnly:
                    state.currentPath = path
                    progress?(state)
                    try source.remove(item.source)
                    report.sourceRemoved += 1
                    report.removedSourcePaths.append(path)
                    state.filesDone += 1
                    progress?(state)

                case .copyFile:
                    let choice = resolution(for: item)
                    if choice == .skip {
                        report.skipped.append(path)
                        continue
                    }
                    state.currentPath = path
                    progress?(state)
                    try copyFile(item, choice: choice, state: &state, report: &report, progress: progress, isCancelled: isCancelled)
                }
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                if item.action == .createFolder { failedFolders.append(path) }
                report.failures.append(TransferFailure(relativePath: path, message: error.localizedDescription))
                if isCancelled() { report.cancelled = true; break }
                if let mtp = error as? MTPError, mtp.breaksSession { break }
            }
        }

        // A move leaves the source's emptied folders behind: remove those, deepest first.
        if kind == .move, !report.cancelled, report.failures.isEmpty {
            for folder in plan.sourceFolders.reversed() where !folder.relativePath.isEmpty {
                if (try? source.removeFolderIfEmpty(folder)) == true {
                    report.sourceRemoved += 1
                    report.removedSourcePaths.append(folder.relativePath)
                }
            }
        }
        progress?(state)
        return report
    }

    private func copyFile(_ item: TransferItem, choice: ConflictResolution?, state: inout TransferProgress,
                          report: inout TransferReport, progress: ((TransferProgress) -> Void)?,
                          isCancelled: () -> Bool) throws {
        var destination = item.source.relativePath
        var replacing: TransferEntry?
        switch choice {
        case .replace: replacing = item.existing
        case .keepBoth: destination = try target.uniqueRelativePath(for: destination)
        case .skip, .none: break
        }
        let size = item.source.side.logicalSize
        let modified = item.source.side.modificationDate
        let baseBytes = state.bytesDone

        // Per-chunk progress is reported on a copy of the state so the running totals stay exact.
        var live = state
        let report1: (Int64) -> Void = { delta in
            live.bytesDone += delta
            progress?(live)
        }

        // A move inside one volume is a rename: no copy, nothing to verify beyond the size.
        if kind == .move, renameWithinVolume, source is LocalTransferEndpoint, let to = target as? LocalTransferEndpoint,
           LocalTransferEndpoint.sameVolume(item.source.side.url, to.url(forRelativePath: destination)) {
            try to.moveHere(item.source, relativePath: destination, replacing: replacing)
            state.bytesDone = baseBytes + size
            state.filesDone += 1
            report.filesCopied += 1
            report.bytesCopied += size
            report.sourceRemoved += 1
            report.writtenPaths.append(destination)
            report.removedSourcePaths.append(item.source.relativePath)
            progress?(state)
            return
        }

        var staged: URL?
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        let stored: Int64
        if let direct = source.localURL(for: item.source) {
            // Nothing staged: the store step is the slow one, so it drives the progress bar.
            stored = try target.store(from: direct, consume: false, relativePath: destination, size: size, modified: modified,
                                      replacing: replacing, progress: report1, isCancelled: isCancelled)
        } else {
            let temp = try target.stagingURL(forRelativePath: destination)
            staged = temp
            // Staged: fetching is the slow step (a phone read); the store is a rename or a short copy.
            try source.fetch(item.source, to: temp, progress: report1, isCancelled: isCancelled)
            let fetched = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard fetched == size else {
                throw TransferError.sizeMismatch(path: item.source.relativePath, expected: size, actual: fetched)
            }
            stored = try target.store(from: temp, consume: true, relativePath: destination, size: size, modified: modified,
                                      replacing: replacing, progress: { _ in }, isCancelled: isCancelled)
            staged = nil
        }
        guard stored == size else {
            throw TransferError.sizeMismatch(path: destination, expected: size, actual: stored)
        }

        state.bytesDone = baseBytes + size
        state.filesDone += 1
        report.filesCopied += 1
        report.bytesCopied += size
        report.writtenPaths.append(destination)
        progress?(state)

        if kind == .move {
            try source.remove(item.source)
            report.sourceRemoved += 1
            report.removedSourcePaths.append(item.source.relativePath)
        }
    }
}
