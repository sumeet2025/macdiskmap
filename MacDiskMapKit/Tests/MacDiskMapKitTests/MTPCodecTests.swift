import XCTest
@testable import MacDiskMapKit

final class MTPCodecTests: XCTestCase {
    typealias F = MTPFixtures

    func testOpenSessionCommandMatchesSpecBytes() {
        let command = MTPContainer.command(MTPOperation.openSession, transactionID: 0, parameters: [1])
        XCTAssertEqual(command.encoded(), F.bytes(F.openSession))
    }

    func testSessionUsesTransactionZeroForOpenSessionThenCountsFromOne() throws {
        let transport = ScriptedTransport([
            F.okResponse(transactionID: 0),
            F.bytes(F.deviceInfoData), F.okResponse(transactionID: 1),
        ])
        let session = MTPSession(transport: transport)
        try session.openSession()
        _ = try session.getDeviceInfo()
        XCTAssertEqual(transport.written[0], F.bytes(F.openSession))
        XCTAssertEqual(try MTPContainer.decode(transport.written[1]).transactionID, 1)
        XCTAssertTrue(session.isOpen)
    }

    func testDecodesDeviceInfoFixture() throws {
        let container = try MTPContainer.decode(F.bytes(F.deviceInfoData))
        XCTAssertEqual(container.type, .data)
        XCTAssertEqual(container.code, MTPOperation.getDeviceInfo)
        let info = try MTPDeviceInfo.decode(container.payload)
        XCTAssertEqual(info.manufacturer, "Google")
        XCTAssertEqual(info.model, "Pixel 8")
        XCTAssertEqual(info.serialNumber, "3A281FDJH00ABC")
        XCTAssertEqual(info.vendorExtensionID, 6)
        XCTAssertTrue(info.isMTP)
        XCTAssertTrue(info.supports(MTPOperation.getObjectPropList))
        XCTAssertEqual(info.playbackFormats, [0x3000, 0x3001, 0x3801])
        XCTAssertEqual(info.displayName, "Pixel 8")
        // Round trip through MacDiskMap's encoder gives the same bytes.
        XCTAssertEqual(info.encoded(), container.payload)
    }

    /// The fixture script, played back as one USB transfer per container.
    private func fullScript() -> [[UInt8]] {
        [
            F.bytes(F.deviceInfoData), F.okResponse(transactionID: 1),
            F.bytes(F.storageIDsData), F.okResponse(transactionID: 2),
            F.bytes(F.storageInfoData), F.okResponse(transactionID: 3),
            F.bytes(F.objectInfoData), F.okResponse(transactionID: 4),
            F.bytes(F.propListData), F.okResponse(transactionID: 5),
        ]
    }

    private func runFullScript(_ transport: ScriptedTransport, file: StaticString = #filePath, line: UInt = #line) throws {
        let session = MTPSession(transport: transport)
        let info = try session.getDeviceInfo()
        XCTAssertEqual(info.model, "Pixel 8", file: file, line: line)

        // 0x00020000 (a card slot with no card) is dropped.
        let ids = try session.getStorageIDs()
        XCTAssertEqual(ids, [0x0001_0001, 0x0002_0001], file: file, line: line)

        let storage = try session.getStorageInfo(0x0001_0001)
        XCTAssertEqual(storage.storageDescription, "Internal shared storage", file: file, line: line)
        XCTAssertEqual(storage.maxCapacity, 256_000_000_000, file: file, line: line)
        XCTAssertEqual(storage.freeSpaceInBytes, 100_000_000_000, file: file, line: line)
        XCTAssertEqual(storage.usedBytes, 156_000_000_000, file: file, line: line)
        XCTAssertEqual(storage.displayName, "Internal shared storage", file: file, line: line)

        let object = try session.getObjectInfo(0x55)
        XCTAssertEqual(object.filename, "VID_20240101.mp4", file: file, line: line)
        XCTAssertEqual(object.parentObject, 0x2A, file: file, line: line)
        XCTAssertNil(object.size, "0xFFFFFFFF means 4 GiB or more", file: file, line: line)
        XCTAssertFalse(object.isFolder, file: file, line: line)
        XCTAssertEqual(object.modificationDate, "20240102T083015.0", file: file, line: line)

        let entries = try session.getObjectPropList(handle: 0x100, property: MTPHandle.all, depth: 1)
        XCTAssertEqual(entries.count, 7, file: file, line: line)
        XCTAssertEqual(entries[0].value, .string("Camera"), file: file, line: line)
        XCTAssertEqual(entries[1].value.uint64, UInt64(MTPObjectFormat.association), file: file, line: line)
        XCTAssertEqual(entries[3].value.uint64, 5_368_709_120, "64-bit ObjectSize", file: file, line: line)
        XCTAssertEqual(entries[5].value, .array([.unsigned(1), .unsigned(2), .unsigned(3)]), file: file, line: line)
        XCTAssertEqual(entries[6].value, .wide(Array(0..<16)), file: file, line: line)
        XCTAssertEqual(session.transactionCount, 5, file: file, line: line)
    }

    func testDecodesSessionScriptOneTransferPerContainer() throws {
        try runFullScript(ScriptedTransport(fullScript()))
    }

    func testJoinsContainersSplitAcrossManyTransfers() throws {
        let transport = ScriptedTransport(fullScript())
        transport.maxRead = 13 // header split mid-way, payloads in many pieces
        try runFullScript(transport)
    }

    func testSkipsZeroLengthPacketsAfterDataPhases() throws {
        var script: [[UInt8]] = []
        for (i, transfer) in fullScript().enumerated() {
            script.append(transfer)
            if i % 2 == 0 { script.append([]) } // ZLP after each data phase
        }
        try runFullScript(ScriptedTransport(script))
    }

    func testResponseInSameTransferAsDataIsKept() throws {
        // Some devices skip the ZLP, so the response arrives in the same transfer as the data's tail.
        let pairs = fullScript()
        var script: [[UInt8]] = []
        var i = 0
        while i < pairs.count { script.append(pairs[i] + pairs[i + 1]); i += 2 }
        try runFullScript(ScriptedTransport(script))
    }

    func testErrorResponseWithoutDataPhase() {
        let transport = ScriptedTransport([
            MTPContainer(type: .response, code: MTPResponseCode.accessDenied, transactionID: 1).encoded(),
        ])
        let session = MTPSession(transport: transport)
        XCTAssertThrowsError(try session.getObjectHandles(storageID: 1, parent: 5)) { error in
            XCTAssertEqual(error as? MTPError, .response(operation: MTPOperation.getObjectHandles, code: MTPResponseCode.accessDenied))
            XCTAssertFalse((error as! MTPError).breaksSession)
        }
    }

    func testMismatchedTransactionIDIsAProtocolViolation() {
        let transport = ScriptedTransport([F.okResponse(transactionID: 9)])
        let session = MTPSession(transport: transport)
        XCTAssertThrowsError(try session.transact(MTPOperation.closeSession)) { error in
            guard case .protocolViolation = error as? MTPError else { return XCTFail("\(error)") }
            XCTAssertTrue((error as! MTPError).breaksSession)
        }
    }

    func testTimeoutWhenDeviceSendsNothing() {
        let session = MTPSession(transport: ScriptedTransport([]))
        XCTAssertThrowsError(try session.getDeviceInfo()) { XCTAssertEqual($0 as? MTPError, .timeout) }
    }

    func testRejectsTruncatedAndCorruptContainers() {
        XCTAssertThrowsError(try MTPContainer.decode([0x10, 0, 0, 0, 2, 0]))
        // Length shorter than the header.
        XCTAssertThrowsError(try MTPContainer.decode([4, 0, 0, 0, 2, 0, 1, 0x10, 1, 0, 0, 0]))
        // Unknown container type.
        XCTAssertThrowsError(try MTPContainer.decode([12, 0, 0, 0, 9, 0, 1, 0x10, 1, 0, 0, 0]))
        // An array claiming a billion elements in a few bytes must not allocate.
        var w = MTPWriter(); w.u32(1_000_000_000); w.u32(1)
        var r = MTPReader(w.bytes)
        XCTAssertThrowsError(try r.u32Array())
        // Prop list with an unknown data type.
        var p = MTPWriter(); p.u32(1); p.u32(1); p.u16(MTPObjectProperty.objectSize); p.u16(0x0123)
        XCTAssertThrowsError(try MTPPropList.decode(p.bytes))
    }

    func testRefusesOversizedDataPhase() {
        var header = MTPWriter()
        header.u32(600 * 1024 * 1024); header.u16(2); header.u16(MTPOperation.getObjectPropList); header.u32(1)
        let session = MTPSession(transport: ScriptedTransport([header.bytes]))
        XCTAssertThrowsError(try session.transact(MTPOperation.getObjectPropList)) { error in
            guard case .malformed = error as? MTPError else { return XCTFail("\(error)") }
        }
    }

    func testStringsRoundTripIncludingNonASCII() throws {
        for text in ["", "a", "Camera", "Фото 📷 写真", String(repeating: "x", count: 300)] {
            var w = MTPWriter(); w.string(text)
            var r = MTPReader(w.bytes)
            let decoded = try r.string()
            // The count is one byte, so strings stop at 254 UTF-16 units plus the NUL.
            XCTAssertEqual(decoded, String(decoding: Array(text.utf16.prefix(254)), as: UTF16.self))
            XCTAssertTrue(r.isAtEnd)
        }
    }

    func testPropListRoundTrip() throws {
        let entries = [
            MTPPropListEntry(handle: 7, property: MTPObjectProperty.objectFileName, dataType: MTPDataType.string, value: .string("a.jpg")),
            MTPPropListEntry(handle: 7, property: MTPObjectProperty.objectSize, dataType: MTPDataType.uint64, value: .unsigned(UInt64(1) << 40)),
            MTPPropListEntry(handle: 7, property: 0xDC8B, dataType: MTPDataType.int16, value: .signed(-5)),
        ]
        XCTAssertEqual(try MTPPropList.decode(MTPPropList.encode(entries)), entries)
    }

    func testDateTimeParsing() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let reference = try XCTUnwrap(MTPDateTime.parse("20240102T083015", defaultTimeZone: utc))
        XCTAssertEqual(reference.timeIntervalSince1970, 1_704_184_215)
        XCTAssertEqual(MTPDateTime.parse("20240102T083015Z")?.timeIntervalSince1970, 1_704_184_215)
        XCTAssertEqual(MTPDateTime.parse("20240102T103015+0200")?.timeIntervalSince1970, 1_704_184_215)
        XCTAssertEqual(MTPDateTime.parse("20240102T083015.5", defaultTimeZone: utc)?.timeIntervalSince1970, 1_704_184_215.5)
        // Zoneless times are the device's local time.
        let jerusalem = TimeZone(identifier: "Asia/Jerusalem")!
        XCTAssertEqual(MTPDateTime.parse("20240102T103015", defaultTimeZone: jerusalem)?.timeIntervalSince1970, 1_704_184_215)
        XCTAssertNil(MTPDateTime.parse(""))
        XCTAssertNil(MTPDateTime.parse("19691231T000000"))
        XCTAssertNil(MTPDateTime.parse("2024-01-02 08:30"))
    }
}
