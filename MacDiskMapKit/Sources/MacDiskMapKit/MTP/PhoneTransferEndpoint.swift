import Foundation

/// One phone storage as a transfer endpoint. Valid only while the `MTPSession` is being driven
/// from its connection's queue (see `MTPConnection.withPhoneEndpoints`).
///
/// Handles come from the scan the comparison was built from. Before anything is read or removed the
/// object is looked up again and its size checked, so a file that changed or was deleted on the
/// phone since the scan is reported instead of being mistaken for another one.
public final class PhoneTransferEndpoint: TransferEndpoint {
    private let session: MTPSession
    public let storageID: UInt32
    private var folderHandles: [String: UInt32] = ["": MTPHandle.root]
    private let tempRoot: URL
    private var stagedCount = 0

    public var isLocal: Bool { false }

    public init(session: MTPSession, storageID: UInt32) {
        self.session = session
        self.storageID = storageID
        self.tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("MacDiskMap-transfer-\(UUID().uuidString)")
    }

    deinit { try? FileManager.default.removeItem(at: tempRoot) }

    // MARK: Lookup

    private func verifiedHandle(_ entry: TransferEntry) throws -> (handle: UInt32, info: MTPObjectInfo) {
        let handle = UInt32(truncatingIfNeeded: entry.side.objectID)
        guard handle != 0, handle != MTPHandle.root else { throw TransferError.changedSinceScan(entry.relativePath) }
        let info: MTPObjectInfo
        do {
            info = try session.getObjectInfo(handle)
        } catch let error as MTPError where error.responseCode == MTPResponseCode.invalidObjectHandle {
            throw TransferError.changedSinceScan(entry.relativePath)
        }
        let wantsFolder = entry.side.kind == .directory
        guard info.isFolder == wantsFolder else { throw TransferError.changedSinceScan(entry.relativePath) }
        if !wantsFolder {
            let size = try session.objectSize(handle, info: info)
            guard Int64(clamping: size) == entry.side.logicalSize else { throw TransferError.changedSinceScan(entry.relativePath) }
        }
        return (handle, info)
    }

    private func children(of parent: UInt32) throws -> [(handle: UInt32, info: MTPObjectInfo)] {
        let handles = try session.getObjectHandles(storageID: storageID, parent: parent)
        return try handles.map { ($0, try session.getObjectInfo($0)) }
    }

    private static func split(_ path: String) -> (parent: String, name: String) {
        RelativePath.split(path)
    }

    private func folderHandle(_ relativePath: String) throws -> UInt32 {
        if let known = folderHandles[relativePath] { return known }
        let (parentPath, name) = Self.split(relativePath)
        let parent = try folderHandle(parentPath)
        guard let found = try children(of: parent).first(where: { $0.info.isFolder && $0.info.filename == name }) else {
            throw TransferError.failed("The folder “\(relativePath)” isn't on the phone.")
        }
        folderHandles[relativePath] = found.handle
        return found.handle
    }

    // MARK: Reading

    public func localURL(for entry: TransferEntry) -> URL? { nil }

    public func stagingURL(forRelativePath path: String) throws -> URL {
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        stagedCount += 1
        return tempRoot.appendingPathComponent("file-\(stagedCount)")
    }

    public func fetch(_ entry: TransferEntry, to destination: URL, progress: (Int64) -> Void, isCancelled: () -> Bool) throws {
        let (handle, _) = try verifiedHandle(entry)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw TransferError.failed("Couldn't create a temporary file for “\(entry.name)”.")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        do {
            let received = try session.getObject(handle, isCancelled: isCancelled) { chunk in
                try output.write(contentsOf: Data(chunk))
                progress(Int64(chunk.count))
            }
            guard Int64(clamping: received) == entry.side.logicalSize else {
                throw TransferError.sizeMismatch(path: entry.relativePath, expected: entry.side.logicalSize, actual: Int64(clamping: received))
            }
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    // MARK: Writing

    public func noteExistingFolder(_ relativePath: String, side: CompareSide) {
        guard !relativePath.isEmpty, side.objectID != 0 else { return }
        folderHandles[relativePath] = UInt32(truncatingIfNeeded: side.objectID)
    }

    public func ensureFolder(_ relativePath: String, existing: TransferEntry?) throws {
        guard folderHandles[relativePath] == nil else { return }
        let (parentPath, name) = Self.split(relativePath)
        let parent = try folderHandle(parentPath)
        folderHandles[relativePath] = try session.createFolder(storageID: storageID, parent: parent, name: name)
    }

    public func uniqueRelativePath(for relativePath: String) throws -> String {
        let (parentPath, name) = Self.split(relativePath)
        let taken = Set(try children(of: try folderHandle(parentPath)).map(\.info.filename))
        let free = KeepBothNaming.firstFree(for: name) { taken.contains($0) }
        return parentPath.isEmpty ? free : parentPath + "/" + free
    }

    public func store(from source: URL, consume: Bool, relativePath: String, size: Int64, modified: Date?,
                      replacing: TransferEntry?, progress: (Int64) -> Void, isCancelled: () -> Bool) throws -> Int64 {
        let (parentPath, name) = Self.split(relativePath)
        let parent = try folderHandle(parentPath)
        if let replacing { try remove(replacing) }

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let handle = try session.createFile(storageID: storageID, parent: parent, name: name, size: UInt64(max(size, 0)),
                                            modified: modified, isCancelled: isCancelled) { count in
            var bytes: [UInt8] = []
            bytes.reserveCapacity(count)
            while bytes.count < count {
                let piece = try input.read(upToCount: count - bytes.count) ?? Data()
                if piece.isEmpty { break }
                bytes.append(contentsOf: piece)
            }
            progress(Int64(bytes.count))
            return bytes
        }
        let stored = Int64(clamping: try session.objectSize(handle))
        if stored != size {
            // A short file left on the phone under the real name would look like a good copy.
            try? session.deleteObject(handle)
            throw TransferError.sizeMismatch(path: relativePath, expected: size, actual: stored)
        }
        return stored
    }

    // MARK: Removing

    public func remove(_ entry: TransferEntry) throws {
        let (handle, _) = try verifiedHandle(entry)
        try session.deleteObject(handle)
    }

    public func removeFolderIfEmpty(_ entry: TransferEntry) throws -> Bool {
        let (handle, _) = try verifiedHandle(entry)
        guard try session.getObjectHandles(storageID: storageID, parent: handle).isEmpty else { return false }
        try session.deleteObject(handle)
        return true
    }
}

extension MTPConnection {
    /// Runs a transfer on the phone's queue with an endpoint per requested storage. The phone is
    /// busy for the whole run: MTP does one thing at a time. Cancelling the task sets `isCancelled`.
    public func withPhoneEndpoints<T>(storageIDs: [UInt32],
                                      _ body: @escaping ([UInt32: PhoneTransferEndpoint], () -> Bool) throws -> T) async throws -> T {
        try await perform { session, isCancelled in
            var endpoints: [UInt32: PhoneTransferEndpoint] = [:]
            for id in storageIDs where endpoints[id] == nil {
                endpoints[id] = PhoneTransferEndpoint(session: session, storageID: id)
            }
            return try body(endpoints, isCancelled)
        }
    }
}
