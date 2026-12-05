import Foundation

/// A bidirectional bulk-pipe connection to an MTP interface.
///
/// Implementations block until the transfer finishes or the timeout passes. `read` returns what one
/// USB transfer delivered: it ends at a short packet (possibly a zero-length packet) or when
/// `maxLength` bytes arrived.
public protocol MTPTransport: AnyObject {
    func write(_ bytes: [UInt8], timeout: TimeInterval) throws
    func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8]
    func close()
    /// Writes one piece of a longer outgoing transfer. `endsTransfer` is true for the last piece;
    /// a transport that terminates transfers with a zero-length packet does it only then, counting
    /// every byte written since the previous piece that ended a transfer.
    func write(_ bytes: [UInt8], timeout: TimeInterval, endsTransfer: Bool) throws
}

public extension MTPTransport {
    func write(_ bytes: [UInt8], timeout: TimeInterval, endsTransfer: Bool) throws {
        try write(bytes, timeout: timeout)
    }
}

/// What a transaction returned.
public struct MTPTransactionResult: Sendable {
    public var responseCode: UInt16
    public var responseParameters: [UInt32]
    /// The data phase from the device, if there was one.
    public var data: [UInt8]?

    public var isOK: Bool { responseCode == MTPResponseCode.ok }
}

/// Runs PTP/MTP transactions over a transport. Not thread-safe: MTP allows one transaction at a
/// time, so callers serialize all use of a session (see `MTPConnection`).
public final class MTPSession {
    public let transport: MTPTransport
    /// Bytes per bulk IN request. A multiple of every USB max packet size (64, 512, 1024).
    public var readChunkSize = 256 * 1024
    /// Largest data phase accepted, so a corrupt length can't make MacDiskMap buffer gigabytes.
    public var maxDataPhase = 512 * 1024 * 1024
    public var defaultTimeout: TimeInterval = 20

    public private(set) var isOpen = false
    public private(set) var transactionCount = 0
    /// Per-operation transaction counts (for diagnostics and tests).
    public private(set) var operationCounts: [UInt16: Int] = [:]

    private var nextTransactionID: UInt32 = 1
    /// Bytes read past the end of the previous container (a device that skips the zero-length
    /// packet can deliver the response in the same transfer as the end of the data).
    fileprivate var pendingBytes: [UInt8] = []

    public init(transport: MTPTransport) {
        self.transport = transport
    }

    // MARK: Transactions

    /// Sends a command and collects the optional data phase and the response.
    @discardableResult
    public func transact(_ operation: UInt16, _ parameters: [UInt32] = [], timeout: TimeInterval? = nil) throws -> MTPTransactionResult {
        let timeout = timeout ?? defaultTimeout
        let transactionID = beginTransaction(operation)

        let command = MTPContainer.command(operation, transactionID: transactionID, parameters: parameters)
        try transport.write(command.encoded(), timeout: timeout)

        var data: [UInt8]?
        var container = try readContainer(timeout: timeout)
        if container.type == .data {
            guard container.transactionID == transactionID else {
                throw MTPError.protocolViolation("data for transaction \(container.transactionID), expected \(transactionID)")
            }
            data = container.payload
            container = try readContainer(timeout: timeout)
        }
        // Events belong on the interrupt pipe, but tolerate one that shows up here.
        var skippedEvents = 0
        while container.type == .event, skippedEvents < 4 {
            skippedEvents += 1
            container = try readContainer(timeout: timeout)
        }
        guard container.type == .response else {
            throw MTPError.protocolViolation("expected a response, got container type \(container.type.rawValue)")
        }
        guard container.transactionID == transactionID else {
            throw MTPError.protocolViolation("response for transaction \(container.transactionID), expected \(transactionID)")
        }
        return MTPTransactionResult(responseCode: container.code, responseParameters: container.parameters, data: data)
    }

    /// Allocates the next transaction ID and counts the operation.
    private func beginTransaction(_ operation: UInt16) -> UInt32 {
        let transactionID: UInt32
        if operation == MTPOperation.openSession {
            // OpenSession is transaction 0; the session's transactions then start at 1.
            transactionID = 0
            nextTransactionID = 1
        } else {
            transactionID = nextTransactionID
            nextTransactionID = nextTransactionID == 0xFFFF_FFFE ? 1 : nextTransactionID + 1
        }
        transactionCount += 1
        operationCounts[operation, default: 0] += 1
        return transactionID
    }

    /// Reads one container, joining as many USB transfers as it spans.
    func readContainer(timeout: TimeInterval) throws -> MTPContainer {
        var buffer = pendingBytes
        pendingBytes = []
        var emptyReads = 0

        func readMore() throws -> Int {
            let chunk = try transport.read(maxLength: readChunkSize, timeout: timeout)
            if chunk.isEmpty {
                // A zero-length packet ending the previous data phase, or a device with nothing yet.
                emptyReads += 1
                if emptyReads > 8 { throw MTPError.protocolViolation("the device kept sending empty packets") }
            } else {
                buffer.append(contentsOf: chunk)
            }
            return chunk.count
        }

        while buffer.count < MTPContainer.headerSize {
            _ = try readMore()
        }
        let header = try MTPContainer.header(from: buffer)

        if header.length == MTPContainer.unknownLength {
            // Over-4 GiB data phase: it ends with a short transfer.
            var last = buffer.count
            while last == readChunkSize || buffer.count == MTPContainer.headerSize {
                last = try readMore()
                if buffer.count > maxDataPhase { throw MTPError.malformed("data phase over \(maxDataPhase) bytes") }
            }
            return try MTPContainer.decode(buffer)
        }

        let length = Int(header.length)
        guard length <= maxDataPhase else {
            throw MTPError.malformed("container of \(length) bytes is too large")
        }
        buffer.reserveCapacity(length)
        while buffer.count < length {
            _ = try readMore()
        }
        if buffer.count > length {
            pendingBytes = Array(buffer[length...])
            buffer.removeSubrange(length...)
        }
        return try MTPContainer.decode(buffer)
    }

    private func expectOK(_ result: MTPTransactionResult, _ operation: UInt16) throws {
        guard result.isOK else { throw MTPError.response(operation: operation, code: result.responseCode) }
    }

    private func expectData(_ result: MTPTransactionResult, _ operation: UInt16) throws -> [UInt8] {
        try expectOK(result, operation)
        guard let data = result.data else {
            throw MTPError.protocolViolation("\(MTPOperation.name(operation)) returned no data")
        }
        return data
    }

    // MARK: Operations

    /// GetDeviceInfo is allowed before a session is open.
    public func getDeviceInfo() throws -> MTPDeviceInfo {
        let result = try transact(MTPOperation.getDeviceInfo)
        return try MTPDeviceInfo.decode(try expectData(result, MTPOperation.getDeviceInfo))
    }

    public func openSession(id: UInt32 = 1) throws {
        let result = try transact(MTPOperation.openSession, [id])
        if result.responseCode == MTPResponseCode.sessionAlreadyOpen {
            // Left open by a previous run of MacDiskMap or another app: close and open a fresh one so
            // transaction IDs start from a known state.
            _ = try? transact(MTPOperation.closeSession)
            let retry = try transact(MTPOperation.openSession, [id])
            if retry.responseCode != MTPResponseCode.sessionAlreadyOpen {
                try expectOK(retry, MTPOperation.openSession)
            }
        } else {
            try expectOK(result, MTPOperation.openSession)
        }
        isOpen = true
    }

    public func closeSession() {
        guard isOpen else { return }
        isOpen = false
        _ = try? transact(MTPOperation.closeSession, timeout: 3)
    }

    /// Storage IDs. Physical stores with no media (lower 16 bits zero) are left out.
    public func getStorageIDs() throws -> [UInt32] {
        let result = try transact(MTPOperation.getStorageIDs)
        var r = MTPReader(try expectData(result, MTPOperation.getStorageIDs))
        return try r.u32Array().filter { $0 & 0xFFFF != 0 }
    }

    public func getStorageInfo(_ storageID: UInt32) throws -> MTPStorageInfo {
        let result = try transact(MTPOperation.getStorageInfo, [storageID])
        return try MTPStorageInfo.decode(try expectData(result, MTPOperation.getStorageInfo), storageID: storageID)
    }

    /// Children of `parent` (`MTPHandle.root` for the top of the storage).
    public func getObjectHandles(storageID: UInt32, format: UInt32 = 0, parent: UInt32, timeout: TimeInterval? = nil) throws -> [UInt32] {
        let result = try transact(MTPOperation.getObjectHandles, [storageID, format, parent], timeout: timeout)
        var r = MTPReader(try expectData(result, MTPOperation.getObjectHandles))
        return try r.u32Array()
    }

    public func getObjectInfo(_ handle: UInt32) throws -> MTPObjectInfo {
        let result = try transact(MTPOperation.getObjectInfo, [handle])
        return try MTPObjectInfo.decode(try expectData(result, MTPOperation.getObjectInfo))
    }

    /// GetObjectPropList. With `depth` 1, `handle` is a folder and the device returns its children
    /// (Android also includes the folder itself). Handle 0 with depth 1 means the root level.
    public func getObjectPropList(handle: UInt32, format: UInt32 = 0, property: UInt32, group: UInt32 = 0,
                                  depth: UInt32, timeout: TimeInterval? = nil) throws -> [MTPPropListEntry] {
        let result = try transact(MTPOperation.getObjectPropList, [handle, format, property, group, depth], timeout: timeout)
        return try MTPPropList.decode(try expectData(result, MTPOperation.getObjectPropList))
    }

    public func getObjectPropValue(handle: UInt32, property: UInt16, dataType: UInt16) throws -> MTPValue {
        let result = try transact(MTPOperation.getObjectPropValue, [handle, UInt32(property)])
        var r = MTPReader(try expectData(result, MTPOperation.getObjectPropValue))
        return try MTPValue.read(type: dataType, from: &r)
    }
}

// MARK: Reading and writing objects

/// Bytes per outgoing bulk piece. A multiple of every USB max packet size (64, 512, 1024).
let mtpWriteChunkSize = 1024 * 1024

extension MTPSession {
    /// Where a new object landed.
    public struct CreatedObject: Equatable, Sendable {
        public var storageID: UInt32
        public var parent: UInt32
        public var handle: UInt32
    }

    /// Reads one container header (12 bytes) plus whatever else arrived with it.
    private func readFirstTransfer(timeout: TimeInterval) throws -> [UInt8] {
        var buffer = pendingBytes
        pendingBytes = []
        var emptyReads = 0
        while buffer.count < MTPContainer.headerSize {
            let chunk = try transport.read(maxLength: readChunkSize, timeout: timeout)
            if chunk.isEmpty {
                emptyReads += 1
                if emptyReads > 8 { throw MTPError.protocolViolation("the device kept sending empty packets") }
            } else {
                buffer.append(contentsOf: chunk)
            }
        }
        return buffer
    }

    private func finishResponse(transactionID: UInt32, timeout: TimeInterval) throws -> MTPContainer {
        var container = try readContainer(timeout: timeout)
        var skippedEvents = 0
        while container.type == .event, skippedEvents < 4 {
            skippedEvents += 1
            container = try readContainer(timeout: timeout)
        }
        guard container.type == .response else {
            throw MTPError.protocolViolation("expected a response, got container type \(container.type.rawValue)")
        }
        guard container.transactionID == transactionID else {
            throw MTPError.protocolViolation("response for transaction \(container.transactionID), expected \(transactionID)")
        }
        return container
    }

    /// GetObject, streamed: the file's bytes go to `sink` as they arrive, so a multi-gigabyte video
    /// never sits in memory. Returns the byte count.
    ///
    /// Cancelling can't abort a transfer part-way (MTP needs a control request that
    /// IOUSBHost doesn't give us here), so the rest of a small object is read and dropped; for a
    /// big one the session is abandoned (it breaks, and the connection closes) rather than leaving
    /// the user waiting for minutes.
    @discardableResult
    public func getObject(_ handle: UInt32, timeout: TimeInterval = 60, isCancelled: () -> Bool = { false },
                          sink: (ArraySlice<UInt8>) throws -> Void) throws -> UInt64 {
        let transactionID = beginTransaction(MTPOperation.getObject)
        try transport.write(MTPContainer.command(MTPOperation.getObject, transactionID: transactionID, parameters: [handle]).encoded(),
                            timeout: timeout)

        var buffer = try readFirstTransfer(timeout: timeout)
        let header = try MTPContainer.header(from: buffer)
        var received: UInt64 = 0
        var cancelled = false
        var sinkError: Error?

        if header.type != .data {
            // No data phase: an error response.
            pendingBytes = buffer
        } else {
            guard header.transactionID == transactionID else {
                throw MTPError.protocolViolation("data for transaction \(header.transactionID), expected \(transactionID)")
            }
            func deliver(_ bytes: ArraySlice<UInt8>) {
                guard !bytes.isEmpty else { return }
                received += UInt64(bytes.count)
                guard !cancelled, sinkError == nil else { return }
                if isCancelled() { cancelled = true; return }
                do { try sink(bytes) } catch { sinkError = error }
            }
            let abandonLimit: UInt64 = 64 * 1024 * 1024
            func checkAbandon(remaining: UInt64) throws {
                if (cancelled || sinkError != nil), remaining > abandonLimit {
                    throw MTPError.transport("The transfer was stopped part-way, so the phone's connection was closed. Click Connect to reconnect.")
                }
            }
            var emptyReads = 0
            if header.length == MTPContainer.unknownLength {
                // Over 4 GiB: the data phase ends with a short transfer.
                deliver(buffer[MTPContainer.headerSize...])
                var last = buffer.count
                while last == readChunkSize || last == MTPContainer.headerSize {
                    let chunk = try transport.read(maxLength: readChunkSize, timeout: timeout)
                    last = chunk.count
                    deliver(chunk[...])
                    try checkAbandon(remaining: UInt64.max)
                }
                buffer = []
            } else {
                let total = Int(header.length) - MTPContainer.headerSize
                var remaining = total
                let firstPayload = buffer[MTPContainer.headerSize...]
                let take = min(firstPayload.count, remaining)
                deliver(firstPayload.prefix(take))
                remaining -= take
                var extra = Array(firstPayload.dropFirst(take))
                while remaining > 0 {
                    try checkAbandon(remaining: UInt64(remaining))
                    let chunk = try transport.read(maxLength: readChunkSize, timeout: timeout)
                    if chunk.isEmpty {
                        emptyReads += 1
                        if emptyReads > 8 { throw MTPError.protocolViolation("the device kept sending empty packets") }
                        continue
                    }
                    let n = min(chunk.count, remaining)
                    deliver(chunk.prefix(n))
                    remaining -= n
                    if n < chunk.count { extra = Array(chunk[n...]) }
                }
                pendingBytes = extra
            }
        }

        let response = try finishResponse(transactionID: transactionID, timeout: timeout)
        guard response.code == MTPResponseCode.ok else {
            throw MTPError.response(operation: MTPOperation.getObject, code: response.code)
        }
        if let sinkError { throw sinkError }
        if cancelled { throw CancellationError() }
        return received
    }

    /// A command with an outgoing data phase (SendObjectInfo).
    @discardableResult
    func transact(_ operation: UInt16, _ parameters: [UInt32], sending data: [UInt8], timeout: TimeInterval? = nil) throws -> MTPTransactionResult {
        let timeout = timeout ?? defaultTimeout
        let transactionID = beginTransaction(operation)
        try transport.write(MTPContainer.command(operation, transactionID: transactionID, parameters: parameters).encoded(), timeout: timeout)
        let container = MTPContainer(type: .data, code: operation, transactionID: transactionID, payload: data)
        try transport.write(container.encoded(), timeout: timeout)
        let response = try finishResponse(transactionID: transactionID, timeout: timeout)
        return MTPTransactionResult(responseCode: response.code, responseParameters: response.parameters, data: nil)
    }

    /// SendObjectInfo: announces a new object (or folder) and returns its handle. `parent` is
    /// `MTPHandle.root` for the top of the storage.
    public func sendObjectInfo(storageID: UInt32, parent: UInt32, info: MTPObjectInfo) throws -> CreatedObject {
        var info = info
        info.storageID = storageID
        info.parentObject = parent == MTPHandle.root ? 0 : parent
        let result = try transact(MTPOperation.sendObjectInfo, [storageID, parent], sending: info.encoded())
        guard result.isOK else {
            throw MTPError.response(operation: MTPOperation.sendObjectInfo, code: result.responseCode)
        }
        let p = result.responseParameters
        guard p.count >= 3 else { throw MTPError.protocolViolation("SendObjectInfo returned no object handle") }
        return CreatedObject(storageID: p[0], parent: p[1], handle: p[2])
    }

    /// SendObject: the data phase for the object announced by the last SendObjectInfo.
    /// `source(n)` must return exactly `n` bytes. Cancelling part-way leaves the device waiting for
    /// data, so it throws a session-breaking error (the connection closes).
    public func sendObject(size: UInt64, timeout: TimeInterval = 60, isCancelled: () -> Bool = { false },
                           source: (Int) throws -> [UInt8]) throws {
        let transactionID = beginTransaction(MTPOperation.sendObject)
        try transport.write(MTPContainer.command(MTPOperation.sendObject, transactionID: transactionID).encoded(), timeout: timeout)

        let total = size + UInt64(MTPContainer.headerSize)
        var header = MTPWriter()
        header.u32(total >= UInt64(MTPContainer.unknownLength) ? MTPContainer.unknownLength : UInt32(total))
        header.u16(MTPContainerType.data.rawValue)
        header.u16(MTPOperation.sendObject)
        header.u32(transactionID)

        var sent: UInt64 = 0
        var first = true
        repeat {
            if !first, isCancelled() {
                throw MTPError.transport("The transfer was stopped part-way, so the phone's connection was closed. Click Connect to reconnect.")
            }
            let want = Int(min(UInt64(mtpWriteChunkSize), size - sent))
            let bytes = want > 0 ? try source(want) : []
            guard bytes.count == want else {
                throw MTPError.transport("The file ended early while it was being sent to the phone.")
            }
            sent += UInt64(want)
            let out = first ? header.bytes + bytes : bytes
            first = false
            try transport.write(out, timeout: timeout, endsTransfer: sent == size)
        } while sent < size

        let response = try finishResponse(transactionID: transactionID, timeout: timeout)
        guard response.code == MTPResponseCode.ok else {
            throw MTPError.response(operation: MTPOperation.sendObject, code: response.code)
        }
    }

    /// Creates a folder and returns its handle.
    public func createFolder(storageID: UInt32, parent: UInt32, name: String) throws -> UInt32 {
        let info = MTPObjectInfo(storageID: storageID, objectFormat: MTPObjectFormat.association, compressedSize: 0,
                                 parentObject: 0, associationType: 1, filename: name)
        return try sendObjectInfo(storageID: storageID, parent: parent, info: info).handle
    }

    /// Announces and sends a whole file. The device chooses the handle.
    public func createFile(storageID: UInt32, parent: UInt32, name: String, size: UInt64, modified: Date?,
                           timeout: TimeInterval = 60, isCancelled: () -> Bool = { false },
                           source: (Int) throws -> [UInt8]) throws -> UInt32 {
        let info = MTPObjectInfo(storageID: storageID, objectFormat: MTPObjectFormat.undefined,
                                 compressedSize: size >= UInt64(UInt32.max) ? UInt32.max : UInt32(size),
                                 parentObject: 0, filename: name,
                                 modificationDate: modified.map { MTPDateTime.format($0) } ?? "")
        let created = try sendObjectInfo(storageID: storageID, parent: parent, info: info)
        try sendObject(size: size, timeout: timeout, isCancelled: isCancelled, source: source)
        return created.handle
    }

    /// DeleteObject (permanent: a phone has no Trash). Folders are deleted with their contents.
    public func deleteObject(_ handle: UInt32) throws {
        let result = try transact(MTPOperation.deleteObject, [handle, 0])
        guard result.isOK else { throw MTPError.response(operation: MTPOperation.deleteObject, code: result.responseCode) }
    }

    /// The 64-bit size of an object (ObjectInfo carries only 32 bits).
    public func objectSize(_ handle: UInt32, info: MTPObjectInfo? = nil) throws -> UInt64 {
        let info = try info ?? getObjectInfo(handle)
        if let size = info.size { return size }
        if case .unsigned(let big) = try getObjectPropValue(handle: handle, property: MTPObjectProperty.objectSize,
                                                            dataType: MTPDataType.uint64) {
            return big
        }
        throw MTPError.malformed("object size")
    }
}
