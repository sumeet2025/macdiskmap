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
    /// Largest data phase accepted, so a corrupt length can't make SpaceMap buffer gigabytes.
    public var maxDataPhase = 512 * 1024 * 1024
    public var defaultTimeout: TimeInterval = 20

    public private(set) var isOpen = false
    public private(set) var transactionCount = 0
    /// Per-operation transaction counts (for diagnostics and tests).
    public private(set) var operationCounts: [UInt16: Int] = [:]

    private var nextTransactionID: UInt32 = 1
    /// Bytes read past the end of the previous container (a device that skips the zero-length
    /// packet can deliver the response in the same transfer as the end of the data).
    private var pending: [UInt8] = []

    public init(transport: MTPTransport) {
        self.transport = transport
    }

    // MARK: Transactions

    /// Sends a command and collects the optional data phase and the response.
    @discardableResult
    public func transact(_ operation: UInt16, _ parameters: [UInt32] = [], timeout: TimeInterval? = nil) throws -> MTPTransactionResult {
        let timeout = timeout ?? defaultTimeout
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

    /// Reads one container, joining as many USB transfers as it spans.
    func readContainer(timeout: TimeInterval) throws -> MTPContainer {
        var buffer = pending
        pending = []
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
            pending = Array(buffer[length...])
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
            // Left open by a previous run of SpaceMap or another app: close and open a fresh one so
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
