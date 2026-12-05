import XCTest
@testable import MacDiskMapKit

final class MTPTransferTests: XCTestCase {
    func open(_ phone: FakeMTPDevice) throws -> MTPSession {
        let session = MTPSession(transport: phone)
        _ = try session.getDeviceInfo()
        try session.openSession()
        return session
    }

    let storage: UInt32 = 0x0001_0001

    private func download(_ session: MTPSession, _ handle: UInt32, isCancelled: () -> Bool = { false }) throws -> [UInt8] {
        var out: [UInt8] = []
        try session.getObject(handle, isCancelled: isCancelled) { out.append(contentsOf: $0) }
        return out
    }

    // MARK: GetObject

    func testGetObjectStreamsExactBytes() throws {
        let phone = FakeMTPDevice()
        let h = phone.add("a.bin", size: 700_001)
        let session = try open(phone)
        XCTAssertEqual(try download(session, h), FakeMTPDevice.pattern(size: 700_001))
    }

    func testGetObjectDeliversInSeveralPiecesWithoutBufferingAll() throws {
        let phone = FakeMTPDevice()
        let h = phone.add("a.bin", size: 1_000_000)
        let session = try open(phone)
        session.readChunkSize = 64 * 1024
        var pieces = 0
        var largest = 0
        var total = 0
        let n = try session.getObject(h) { chunk in pieces += 1; largest = max(largest, chunk.count); total += chunk.count }
        XCTAssertEqual(n, 1_000_000)
        XCTAssertEqual(total, 1_000_000)
        XCTAssertGreaterThan(pieces, 10)
        XCTAssertLessThanOrEqual(largest, 64 * 1024)
    }

    func testGetObjectHandlesZeroLengthPacketAndEmptyFile() throws {
        let phone = FakeMTPDevice()
        phone.sendZLPAfterData = true
        let empty = phone.add("empty", size: 0)
        let aligned = phone.add("aligned", size: 512 * 1024 - 12) // data container is exactly 512 KiB
        let session = try open(phone)
        XCTAssertEqual(try download(session, empty), [])
        XCTAssertEqual(try download(session, aligned), FakeMTPDevice.pattern(size: 512 * 1024 - 12))
        XCTAssertEqual(try session.getStorageIDs(), [storage], "session still in step")
    }

    func testGetObjectDeviceErrorLeavesSessionUsable() throws {
        let phone = FakeMTPDevice()
        let h = phone.add("locked.bin", size: 10)
        phone.deniedObjects = [h]
        let session = try open(phone)
        XCTAssertThrowsError(try download(session, h)) {
            XCTAssertEqual(($0 as? MTPError)?.responseCode, MTPResponseCode.accessDenied)
        }
        XCTAssertThrowsError(try download(session, 0x9999)) {
            XCTAssertEqual(($0 as? MTPError)?.responseCode, MTPResponseCode.invalidObjectHandle)
        }
        XCTAssertEqual(try session.getStorageIDs(), [storage])
    }

    func testSinkErrorAbortsButKeepsSessionInStep() throws {
        struct Boom: Error {}
        let phone = FakeMTPDevice()
        let h = phone.add("a.bin", size: 300_000)
        let session = try open(phone)
        XCTAssertThrowsError(try session.getObject(h) { _ in throw Boom() }) { XCTAssertTrue($0 is Boom) }
        XCTAssertEqual(try session.getStorageIDs(), [storage], "the rest of the data was read and dropped")
    }

    func testCancelledSmallTransferDrainsAndThrowsCancellation() throws {
        let phone = FakeMTPDevice()
        let h = phone.add("a.bin", size: 300_000)
        let session = try open(phone)
        session.readChunkSize = 64 * 1024
        var delivered = 0
        XCTAssertThrowsError(try session.getObject(h, isCancelled: { delivered >= 1 }) { _ in delivered += 1 }) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(try session.getStorageIDs(), [storage])
    }

    func testCancelledHugeTransferAbandonsSession() throws {
        let phone = FakeMTPDevice()
        let h = phone.add("big.bin", size: 80 * 1024 * 1024)
        phone.add("x", size: 0)
        let session = try open(phone)
        session.readChunkSize = 4 * 1024 * 1024 // keeps the test quick
        var delivered = 0
        XCTAssertThrowsError(try session.getObject(h, isCancelled: { delivered >= 1 }) { _ in delivered += 1 }) {
            XCTAssertEqual(($0 as? MTPError)?.breaksSession, true)
        }
    }

    func testGetObjectOverFourGiBLengthReadsUntilShortTransfer() throws {
        // A device that sends 0xFFFFFFFF as the container length for a data phase over 4 GiB.
        let payload = FakeMTPDevice.pattern(size: 300_000)
        let transport = ScriptedTransport([])
        var data = MTPWriter()
        data.u32(MTPContainer.unknownLength); data.u16(MTPContainerType.data.rawValue)
        data.u16(MTPOperation.getObject); data.u32(1)
        data.raw(payload)
        // Transfers of exactly the read size, then a short one that ends the data phase.
        let bytes = data.bytes
        let chunk = 64 * 1024
        var transfers: [[UInt8]] = []
        var index = 0
        while index < bytes.count { transfers.append(Array(bytes[index..<min(bytes.count, index + chunk)])); index += chunk }
        if bytes.count % chunk == 0 { transfers.append([]) }
        transfers.append(MTPFixtures.okResponse(transactionID: 1))
        transport.transfers = transfers
        let session = MTPSession(transport: transport)
        session.readChunkSize = chunk
        var out: [UInt8] = []
        let n = try session.getObject(7) { out.append(contentsOf: $0) }
        XCTAssertEqual(n, UInt64(payload.count))
        XCTAssertEqual(out, payload)
    }

    // MARK: SendObjectInfo / SendObject

    func testCreateFileStoresContentUnderTheRightParent() throws {
        let phone = FakeMTPDevice()
        let folder = phone.add("Download", folder: true)
        let session = try open(phone)
        let content = FakeMTPDevice.pattern(size: 123_456)
        var offset = 0
        let handle = try session.createFile(storageID: storage, parent: folder, name: "new.bin", size: UInt64(content.count),
                                            modified: Date(timeIntervalSince1970: 1_700_000_000)) { n in
            defer { offset += n }
            return Array(content[offset..<(offset + n)])
        }
        XCTAssertEqual(phone.bytes(of: handle), content)
        XCTAssertEqual(phone.objects[handle]?.parent, folder)
        XCTAssertEqual(phone.objects[handle]?.name, "new.bin")
        XCTAssertEqual(phone.objects[handle]?.size, UInt64(content.count))
        XCTAssertEqual(try session.objectSize(handle), UInt64(content.count))
        XCTAssertEqual(MTPDateTime.parse(phone.objects[handle]!.modified)?.timeIntervalSince1970 ?? 0, 1_700_000_000, accuracy: 1)
    }

    func testCreateFileAtStorageRootAndEmptyFile() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        let h = try session.createFile(storageID: storage, parent: MTPHandle.root, name: "empty.txt", size: 0, modified: nil) { _ in [] }
        XCTAssertEqual(phone.objects[h]?.parent, 0)
        XCTAssertEqual(phone.bytes(of: h), [])
        XCTAssertEqual(phone.writes.last, FakeMTPDevice.WriteRecord(count: 12, endsTransfer: true), "just the data header")
    }

    func testLargeUploadIsSplitAndOnlyTheLastPieceEndsTheTransfer() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        let size = mtpWriteChunkSize * 2 + 4321
        let content = FakeMTPDevice.pattern(size: size)
        var offset = 0
        let handle = try session.createFile(storageID: storage, parent: MTPHandle.root, name: "big.bin", size: UInt64(size), modified: nil) { n in
            defer { offset += n }
            return Array(content[offset..<(offset + n)])
        }
        XCTAssertEqual(phone.bytes(of: handle), content)
        // SendObjectInfo command + data, SendObject command, then 3 data pieces (header rides with the first).
        let dataWrites = phone.writes.suffix(3)
        XCTAssertEqual(dataWrites.map(\.count), [12 + mtpWriteChunkSize, mtpWriteChunkSize, 4321])
        XCTAssertEqual(dataWrites.map(\.endsTransfer), [false, false, true])
    }

    func testCreateFolderThenFilesInsideIt() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        let folder = try session.createFolder(storageID: storage, parent: MTPHandle.root, name: "Backup")
        let sub = try session.createFolder(storageID: storage, parent: folder, name: "2024")
        let file = try session.createFile(storageID: storage, parent: sub, name: "a.txt", size: 3, modified: nil) { _ in [1, 2, 3] }
        XCTAssertEqual(phone.objects[folder]?.isFolder, true)
        XCTAssertEqual(phone.objects[sub]?.parent, folder)
        XCTAssertEqual(phone.objects[file]?.parent, sub)
        XCTAssertEqual(phone.bytes(of: file), [1, 2, 3])
    }

    func testSendObjectWithoutObjectInfoIsRefusedAndSessionSurvives() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        XCTAssertThrowsError(try session.sendObject(size: 3) { _ in [1, 2, 3] }) {
            XCTAssertEqual(($0 as? MTPError)?.responseCode, MTPResponseCode.noValidObjectInfo)
        }
        XCTAssertEqual(try session.getStorageIDs(), [storage])
    }

    func testDeviceRefusingTheInfoOrTheDataReportsAnErrorAndStaysInStep() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        phone.sendObjectInfoErrorCode = MTPResponseCode.storeFull
        XCTAssertThrowsError(try session.createFile(storageID: storage, parent: MTPHandle.root, name: "a", size: 1, modified: nil) { _ in [1] }) {
            XCTAssertEqual(($0 as? MTPError)?.responseCode, MTPResponseCode.storeFull)
        }
        phone.sendObjectInfoErrorCode = nil
        phone.sendObjectErrorCode = MTPResponseCode.generalError
        XCTAssertThrowsError(try session.createFile(storageID: storage, parent: MTPHandle.root, name: "b", size: 1, modified: nil) { _ in [1] }) {
            XCTAssertEqual(($0 as? MTPError)?.responseCode, MTPResponseCode.generalError)
        }
        XCTAssertEqual(try session.getStorageIDs(), [storage])
    }

    func testShortSourceThrowsInsteadOfSendingGarbage() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        XCTAssertThrowsError(try session.createFile(storageID: storage, parent: MTPHandle.root, name: "a", size: 10, modified: nil) { _ in [1, 2] }) {
            XCTAssertEqual(($0 as? MTPError)?.breaksSession, true)
        }
    }

    func testCancellingAnUploadPartWayBreaksTheSession() throws {
        let phone = FakeMTPDevice()
        let session = try open(phone)
        let size = mtpWriteChunkSize * 3
        var pieces = 0
        XCTAssertThrowsError(try session.createFile(storageID: storage, parent: MTPHandle.root, name: "a", size: UInt64(size), modified: nil,
                                                    isCancelled: { pieces >= 1 }) { n in pieces += 1; return [UInt8](repeating: 1, count: n) }) {
            XCTAssertEqual(($0 as? MTPError)?.breaksSession, true)
        }
    }

    func testObjectSizeUsesThe64BitPropertyOverFourGiB() throws {
        let phone = FakeMTPDevice()
        let h = phone.add("huge.mkv", size: 6_000_000_000)
        let session = try open(phone)
        XCTAssertEqual(try session.objectSize(h), 6_000_000_000)
    }

    // MARK: DeleteObject

    func testDeleteObjectRemovesFolderContentsAndRejectsUnknownHandles() throws {
        let phone = FakeMTPDevice()
        let folder = phone.add("Old", folder: true)
        let inner = phone.add("a.txt", in: folder, size: 1)
        let keep = phone.add("keep.txt", size: 1)
        let session = try open(phone)
        try session.deleteObject(folder)
        XCTAssertNil(phone.objects[folder])
        XCTAssertNil(phone.objects[inner])
        XCTAssertNotNil(phone.objects[keep])
        XCTAssertThrowsError(try session.deleteObject(folder)) {
            XCTAssertEqual(($0 as? MTPError)?.responseCode, MTPResponseCode.invalidObjectHandle)
        }
        phone.deleteErrorCode = MTPResponseCode.accessDenied
        XCTAssertThrowsError(try session.deleteObject(keep))
        XCTAssertNotNil(phone.objects[keep])
    }

    func testDateFormatRoundTrips() {
        let date = Date(timeIntervalSince1970: 1_700_000_123)
        let text = MTPDateTime.format(date)
        XCTAssertEqual(text.count, 15)
        XCTAssertEqual(MTPDateTime.parse(text)?.timeIntervalSince1970 ?? 0, date.timeIntervalSince1970, accuracy: 1)
    }
}
