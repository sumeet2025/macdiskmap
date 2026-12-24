import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The Mac's own disk, rooted at one compared folder.
public final class LocalTransferEndpoint: TransferEndpoint {
    public let root: URL
    private let fileManager = FileManager.default
    private let trash: (URL) throws -> Void

    public var isLocal: Bool { true }

    /// `trash` moves an item to the Trash. The default uses `FileManager.trashItem` on macOS; tests
    /// (and Linux, which has no Trash) pass their own.
    public init(root: URL, trash: ((URL) throws -> Void)? = nil) {
        self.root = root.standardizedFileURL
        self.trash = trash ?? { url in
            #if os(macOS)
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            #else
            try FileManager.default.removeItem(at: url)
            #endif
        }
    }

    public func url(forRelativePath path: String) -> URL {
        path.isEmpty ? root : path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    // MARK: Reading

    public func localURL(for entry: TransferEntry) -> URL? { entry.side.url }

    public func stagingURL(forRelativePath path: String) throws -> URL {
        let destination = url(forRelativePath: path)
        let folder = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(".macdiskmap-partial-\(UUID().uuidString)")
    }

    public func fetch(_ entry: TransferEntry, to destination: URL, progress: (Int64) -> Void, isCancelled: () -> Bool) throws {
        try Self.copyChunked(from: entry.side.url, to: destination, progress: progress, isCancelled: isCancelled)
    }

    // MARK: Writing

    public func noteExistingFolder(_ relativePath: String, side: CompareSide) {}

    public func ensureFolder(_ relativePath: String, existing: TransferEntry?) throws {
        let folder = url(forRelativePath: relativePath)
        let (status, info) = POSIX.lstatPath(folder.path)
        if status == 0 {
            let kind = POSIX.kind(of: info.st_mode)
            if kind == .directory { return }
            if kind == .symbolicLink {
                let (targetStatus, targetInfo) = POSIX.statPath(folder.path)
                if targetStatus == 0 && POSIX.kind(of: targetInfo.st_mode) == .directory { return }
            }
            throw TransferError.failed("“\(relativePath)” exists and isn't a folder.")
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public func uniqueRelativePath(for relativePath: String) throws -> String {
        let (parent, name) = RelativePath.split(relativePath)
        let free = KeepBothNaming.firstFree(for: name) { candidate in
            let path = parent.isEmpty ? candidate : parent + "/" + candidate
            return POSIX.lstatPath(url(forRelativePath: path).path).status == 0
        }
        return parent.isEmpty ? free : parent + "/" + free
    }

    public func store(from source: URL, consume: Bool, relativePath: String, size: Int64, modified: Date?,
                      replacing: TransferEntry?, progress: (Int64) -> Void, isCancelled: () -> Bool) throws -> Int64 {
        let destination = url(forRelativePath: relativePath)
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Write beside the destination first, so a failure or cancel never leaves half a file under
        // the real name, and the old file is only moved away once the new one is complete.
        let partial: URL
        if consume {
            partial = source
        } else {
            partial = destination.deletingLastPathComponent().appendingPathComponent(".macdiskmap-partial-\(UUID().uuidString)")
            do {
                try Self.copyChunked(from: source, to: partial, progress: progress, isCancelled: isCancelled)
            } catch {
                try? fileManager.removeItem(at: partial)
                throw error
            }
        }
        do {
            if POSIX.lstatPath(destination.path).status == 0 {
                guard replacing != nil else {
                    throw TransferError.failed("“\(relativePath)” already exists and wasn't marked to be replaced.")
                }
                try trash(destination)
            }
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            if !consume { try? fileManager.removeItem(at: partial) }
            throw error
        }
        #if os(macOS)
        if consume, let modified {
            try? fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
        }
        #else
        if let modified {
            try? fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
        }
        #endif
        let attributes = try fileManager.attributesOfItem(atPath: destination.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? -1
    }

    // MARK: Removing

    public func remove(_ entry: TransferEntry) throws {
        try trash(entry.side.url)
    }

    public func removeFolderIfEmpty(_ entry: TransferEntry) throws -> Bool {
        let folder = entry.side.url
        let contents = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
        // Finder's bookkeeping file doesn't count as content.
        guard contents.filter({ $0 != ".DS_Store" }).isEmpty else { return false }
        try trash(folder)
        return true
    }

    // MARK: Same-volume moves

    /// True when `a` and `b` are on one volume, where a move is a rename.
    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func device(_ url: URL) -> UInt64? {
            var probe = url
            while POSIX.lstatPath(probe.path).status != 0, probe.pathComponents.count > 1 {
                probe = probe.deletingLastPathComponent()
            }
            let (status, info) = POSIX.lstatPath(probe.path)
            return status == 0 ? POSIX.deviceID(info) : nil
        }
        guard let x = device(a), let y = device(b) else { return false }
        return x == y
    }

    /// Renames `entry` into place on the same volume (a move needing no copy). The existing file at
    /// the destination goes to the Trash first if `replacing` is given.
    public func moveHere(_ entry: TransferEntry, relativePath: String, replacing: TransferEntry?) throws {
        let destination = url(forRelativePath: relativePath)
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if POSIX.lstatPath(destination.path).status == 0 {
            guard replacing != nil else { throw TransferError.failed("“\(relativePath)” already exists and wasn't marked to be replaced.") }
            try trash(destination)
        }
        try fileManager.moveItem(at: entry.side.url, to: destination)
    }

    // MARK: Copying

    #if os(macOS)
    private final class CopyfileProgressBox {
        let progress: (Int64) -> Void
        let isCancelled: () -> Bool
        var lastCopied: Int64 = 0

        init(progress: @escaping (Int64) -> Void, isCancelled: @escaping () -> Bool) {
            self.progress = progress
            self.isCancelled = isCancelled
        }
    }
    #endif

    static func copyChunked(from source: URL, to destination: URL, progress: (Int64) -> Void, isCancelled: () -> Bool) throws {
        if isCancelled() { throw CancellationError() }
        #if os(macOS)
        try withoutActuallyEscaping(progress) { escapedProgress in
            try withoutActuallyEscaping(isCancelled) { escapedCancel in
                let state = copyfile_state_alloc()
                defer { copyfile_state_free(state) }

                let box = CopyfileProgressBox(progress: escapedProgress, isCancelled: escapedCancel)
                let ctx = Unmanaged.passUnretained(box).toOpaque()
                let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
                    guard let ctx else { return COPYFILE_CONTINUE }
                    let box = Unmanaged<CopyfileProgressBox>.fromOpaque(ctx).takeUnretainedValue()
                    if box.isCancelled() { return COPYFILE_QUIT }
                    if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS, let state {
                        var copied: off_t = 0
                        if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                            let current = Int64(copied)
                            let delta = current - box.lastCopied
                            if delta > 0 {
                                box.lastCopied = current
                                box.progress(delta)
                            }
                        }
                    }
                    return COPYFILE_CONTINUE
                }
                copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
                copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), ctx)

                let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE)
                if copyfile(source.path, destination.path, state, flags) != 0 {
                    let code = POSIX.currentErrno
                    try? FileManager.default.removeItem(at: destination)
                    if code == ECANCELED || escapedCancel() { throw CancellationError() }
                    throw TransferError.failed("Couldn't copy “\(source.lastPathComponent)”: \(POSIX.errorDescription(code)).")
                }
                // APFS clone completes in one syscall without COPYFILE_PROGRESS callbacks; report the size.
                if box.lastCopied == 0 {
                    let (status, info) = POSIX.lstatPath(source.path)
                    if status == 0 && info.st_size > 0 {
                        escapedProgress(Int64(info.st_size))
                    }
                }
            }
        }
        #else
        let fm = FileManager.default
        let (srcStatus, srcInfo) = POSIX.lstatPath(source.path)
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw TransferError.failed("Couldn't create “\(destination.lastPathComponent)”.")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while true {
            if isCancelled() {
                try? output.close()
                try? fm.removeItem(at: destination)
                throw CancellationError()
            }
            let chunk = try input.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            try output.write(contentsOf: chunk)
            progress(Int64(chunk.count))
        }
        if srcStatus == 0 {
            _ = destination.path.withCString { chmod($0, srcInfo.st_mode & 0o7777) }
            try? fm.setAttributes([.modificationDate: POSIX.modificationDate(srcInfo)], ofItemAtPath: destination.path)
        }
        #endif
    }
}
