import Foundation
@testable import SpaceMapKit

/// An in-memory MTP responder that behaves like an Android phone, for scanner tests.
final class FakeMTPDevice: MTPTransport {
    struct Object {
        var handle: UInt32
        var parent: UInt32 // 0 = storage root
        var storage: UInt32
        var name: String
        var isFolder: Bool
        var size: UInt64 = 0
        var modified = "20240315T101500"
    }

    var deviceInfo: MTPDeviceInfo
    var storages: [MTPStorageInfo]
    private(set) var objects: [UInt32: Object] = [:]
    private var nextHandle: UInt32 = 0x100

    // Behaviour switches.
    var locked = false
    var supportsPropList = true
    /// Answer every GetObjectPropList with this response code.
    var propListErrorCode: UInt16?
    /// Objects left out of property lists (forces the GetObjectInfo fallback for them).
    var omittedFromPropList: Set<UInt32> = []
    /// Folders whose listing is refused.
    var deniedFolders: Set<UInt32> = []
    var sessionAlreadyOpen = false
    var sendZLPAfterData = false

    private(set) var operations: [UInt16] = []
    private var outbox: [[UInt8]] = []
    private(set) var closed = false

    init(storages: [MTPStorageInfo] = [FakeMTPDevice.internalStorage]) {
        var ops: [UInt16] = [0x1001, 0x1002, 0x1003, 0x1004, 0x1005, 0x1007, 0x1008, 0x1009, 0x9803, 0x9805]
        ops.sort()
        deviceInfo = MTPDeviceInfo(operationsSupported: ops, manufacturer: "Google", model: "Pixel 8", serialNumber: "FAKE123")
        self.storages = storages
    }

    static let internalStorage = MTPStorageInfo(storageID: 0x0001_0001, maxCapacity: 128_000_000_000,
                                                freeSpaceInBytes: 28_000_000_000, storageDescription: "Internal shared storage")

    @discardableResult
    func add(_ name: String, in parent: UInt32 = 0, folder: Bool = false, size: UInt64 = 0,
             storage: UInt32 = 0x0001_0001) -> UInt32 {
        let handle = nextHandle
        nextHandle += 1
        objects[handle] = Object(handle: handle, parent: parent, storage: storage, name: name, isFolder: folder, size: size)
        return handle
    }

    func count(_ op: UInt16) -> Int { operations.filter { $0 == op }.count }

    // MARK: MTPTransport

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        guard !closed else { throw MTPError.deviceDisconnected }
        let command = try MTPContainer.decode(bytes)
        XCTAssertEqualOrFail(command.type, .command)
        operations.append(command.code)
        handle(command)
    }

    func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        guard !outbox.isEmpty else { throw MTPError.timeout }
        var first = outbox.removeFirst()
        if first.count > maxLength {
            outbox.insert(Array(first[maxLength...]), at: 0)
            first = Array(first[..<maxLength])
        }
        return first
    }

    func close() { closed = true }

    // MARK: Responder

    private func respond(_ command: MTPContainer, _ code: UInt16, data: [UInt8]? = nil) {
        if let data {
            outbox.append(MTPContainer(type: .data, code: command.code, transactionID: command.transactionID, payload: data).encoded())
            if sendZLPAfterData { outbox.append([]) }
        }
        outbox.append(MTPContainer(type: .response, code: code, transactionID: command.transactionID).encoded())
    }

    private func children(of parent: UInt32, storage: UInt32?) -> [Object] {
        objects.values
            .filter { $0.parent == parent && (storage == nil || $0.storage == storage) }
            .sorted { $0.handle < $1.handle }
    }

    private func handle(_ command: MTPContainer) {
        let p = command.parameters
        func param(_ i: Int) -> UInt32 { i < p.count ? p[i] : 0 }
        switch command.code {
        case MTPOperation.getDeviceInfo:
            respond(command, MTPResponseCode.ok, data: deviceInfo.encoded())
        case MTPOperation.openSession:
            if sessionAlreadyOpen {
                sessionAlreadyOpen = false
                respond(command, MTPResponseCode.sessionAlreadyOpen)
            } else {
                respond(command, MTPResponseCode.ok)
            }
        case MTPOperation.closeSession:
            respond(command, MTPResponseCode.ok)
        case MTPOperation.getStorageIDs:
            var w = MTPWriter()
            w.u32Array(locked ? [] : storages.map(\.storageID))
            respond(command, MTPResponseCode.ok, data: w.bytes)
        case MTPOperation.getStorageInfo:
            if let s = storages.first(where: { $0.storageID == param(0) }) {
                respond(command, MTPResponseCode.ok, data: s.encoded())
            } else {
                respond(command, MTPResponseCode.invalidStorageID)
            }
        case MTPOperation.getObjectHandles:
            let parent = param(2) == MTPHandle.root ? 0 : param(2)
            if deniedFolders.contains(parent) {
                respond(command, MTPResponseCode.accessDenied)
                return
            }
            var w = MTPWriter()
            w.u32Array(children(of: parent, storage: param(0)).map(\.handle))
            respond(command, MTPResponseCode.ok, data: w.bytes)
        case MTPOperation.getObjectInfo:
            guard let o = objects[param(0)] else { return respond(command, MTPResponseCode.invalidObjectHandle) }
            let info = MTPObjectInfo(storageID: o.storage, objectFormat: o.isFolder ? MTPObjectFormat.association : MTPObjectFormat.undefined,
                                     compressedSize: o.size >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(o.size),
                                     parentObject: o.parent, associationType: o.isFolder ? 1 : 0,
                                     filename: o.name, modificationDate: o.modified)
            respond(command, MTPResponseCode.ok, data: info.encoded())
        case MTPOperation.getObjectPropValue:
            guard let o = objects[param(0)], param(1) == UInt32(MTPObjectProperty.objectSize) else {
                return respond(command, MTPResponseCode.invalidObjectPropCode)
            }
            var w = MTPWriter(); w.u64(o.size)
            respond(command, MTPResponseCode.ok, data: w.bytes)
        case MTPOperation.getObjectPropList:
            guard supportsPropList else { return respond(command, MTPResponseCode.operationNotSupported) }
            if let code = propListErrorCode { return respond(command, code) }
            let handle = param(0), property = param(2), depth = param(4)
            guard depth == 0 || depth == 1 else { return respond(command, MTPResponseCode.specificationByDepthUnsupported) }
            var listed: [Object] = []
            if depth == 1 {
                listed = children(of: handle, storage: nil) // handle 0 = root level of every storage
                if let me = objects[handle] { listed.append(me) } // Android includes the folder itself
            } else if let me = objects[handle] {
                listed = [me]
            }
            var entries: [MTPPropListEntry] = []
            for o in listed where !omittedFromPropList.contains(o.handle) {
                func add(_ prop: UInt16, _ type: UInt16, _ value: MTPValue) {
                    if property == MTPHandle.all || property == UInt32(prop) {
                        entries.append(MTPPropListEntry(handle: o.handle, property: prop, dataType: type, value: value))
                    }
                }
                add(MTPObjectProperty.storageID, MTPDataType.uint32, .unsigned(UInt64(o.storage)))
                add(MTPObjectProperty.objectFormat, MTPDataType.uint16,
                    .unsigned(UInt64(o.isFolder ? MTPObjectFormat.association : MTPObjectFormat.undefined)))
                add(MTPObjectProperty.objectSize, MTPDataType.uint64, .unsigned(o.size))
                add(MTPObjectProperty.objectFileName, MTPDataType.string, .string(o.name))
                add(MTPObjectProperty.dateModified, MTPDataType.string, .string(o.modified))
                add(MTPObjectProperty.parentObject, MTPDataType.uint32, .unsigned(UInt64(o.parent)))
            }
            respond(command, MTPResponseCode.ok, data: MTPPropList.encode(entries))
        default:
            respond(command, MTPResponseCode.operationNotSupported)
        }
    }
}

private func XCTAssertEqualOrFail<T: Equatable>(_ a: T, _ b: T) {
    precondition(a == b, "unexpected container: \(a) != \(b)")
}
