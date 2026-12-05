import XCTest
@testable import MacDiskMapKit

final class MTPScannerTests: XCTestCase {
    /// Internal storage with DCIM/Camera (8 photos + a 5 GiB video), Download, an empty folder, and a root file.
    func makePhone() -> (FakeMTPDevice, camera: UInt32, download: UInt32) {
        let phone = FakeMTPDevice()
        let dcim = phone.add("DCIM", folder: true)
        let camera = phone.add("Camera", in: dcim, folder: true)
        for i in 0..<8 { phone.add("IMG_\(i).jpg", in: camera, size: 3_000_000) }
        phone.add("VID_big.mp4", in: camera, size: 5_368_709_120)
        let download = phone.add("Download", folder: true)
        phone.add("manual.pdf", in: download, size: 1_234_567)
        phone.add("Empty", folder: true)
        phone.add(".nomedia", size: 0)
        return (phone, camera, download)
    }

    func scan(_ phone: FakeMTPDevice, options: MTPScanOptions = MTPScanOptions(),
              isCancelled: @escaping () -> Bool = { false },
              progress: ((ScanProgress) -> Void)? = nil) throws -> MTPScanOutcome {
        let session = MTPSession(transport: phone)
        let info = try session.getDeviceInfo()
        try session.openSession()
        let storage = try session.getStorageInfo(try session.getStorageIDs()[0])
        return try MTPScanner(options: options).scan(
            session: session, deviceInfo: info, storage: storage,
            rootURL: MTPLocation.url(deviceKey: "FAKE123", storage: storage),
            isCancelled: isCancelled, progress: progress)
    }

    private func assertExpectedTree(_ root: FileNode, file: StaticString = #filePath, line: UInt = #line) {
        let expected: Int64 = 8 * 3_000_000 + 5_368_709_120 + 1_234_567
        XCTAssertEqual(root.name, "Internal shared storage", file: file, line: line)
        XCTAssertEqual(root.logicalSize, expected, file: file, line: line)
        XCTAssertEqual(root.allocatedSize, expected, "phones have one size", file: file, line: line)
        XCTAssertEqual(root.fileCount, 11, file: file, line: line)
        XCTAssertEqual(root.folderCount, 4, file: file, line: line)
        let camera = root.children.first { $0.name == "DCIM" }?.children.first { $0.name == "Camera" }
        XCTAssertEqual(camera?.children.count, 9, file: file, line: line)
        XCTAssertEqual(camera?.children.first { $0.name == "VID_big.mp4" }?.logicalSize, 5_368_709_120, file: file, line: line)
        XCTAssertEqual(camera?.url.path, "/Internal shared storage/DCIM/Camera", file: file, line: line)
        XCTAssertEqual(camera?.isDirectory, true, file: file, line: line)
        XCTAssertNotNil(camera?.children.first?.modificationDate, file: file, line: line)
    }

    func testScanWithPropertyListsBuildsTree() throws {
        let (phone, _, _) = makePhone()
        let outcome = try scan(phone)
        assertExpectedTree(outcome.result.root)
        XCTAssertTrue(outcome.stats.propListEnabledAtEnd)
        // Camera (9 objects) uses lists: one request per property. Folders under 5 objects
        // (root 4, DCIM 1, Download 1) use ObjectInfo instead.
        XCTAssertEqual(outcome.stats.propListRequests, 4)
        XCTAssertEqual(outcome.stats.objectInfoRequests, 6)
        XCTAssertEqual(outcome.stats.folderListings, 5)
        XCTAssertEqual(outcome.stats.largeSizeRequests, 0, "the list's ObjectSize is already 64-bit")
        XCTAssertFalse(outcome.result.root.url.isFileURL)
        XCTAssertEqual(outcome.result.progress.filesScanned, 11)
    }

    func testFallsBackToObjectInfoWithoutPropertyLists() throws {
        let (phone, _, _) = makePhone()
        phone.supportsPropList = false
        phone.deviceInfo.operationsSupported.removeAll { $0 == MTPOperation.getObjectPropList }
        let outcome = try scan(phone)
        assertExpectedTree(outcome.result.root)
        XCTAssertEqual(outcome.stats.propListRequests, 0)
        XCTAssertEqual(outcome.stats.objectInfoRequests, 15)
        // The 5 GiB video's ObjectInfo size is 0xFFFFFFFF, so its 64-bit size was asked for.
        XCTAssertEqual(outcome.stats.largeSizeRequests, 1)
    }

    func testDisablesPropertyListsWhenDeviceRefusesThem() throws {
        let (phone, _, _) = makePhone()
        phone.propListErrorCode = MTPResponseCode.specificationByDepthUnsupported
        let outcome = try scan(phone)
        assertExpectedTree(outcome.result.root)
        XCTAssertFalse(outcome.stats.propListEnabledAtEnd)
        XCTAssertEqual(outcome.stats.propListRequests, 1, "gives up after the first refusal")
        XCTAssertEqual(phone.count(MTPOperation.getObjectPropList), 1)
    }

    func testFillsObjectsMissingFromThePropertyList() throws {
        let (phone, camera, _) = makePhone()
        let missing = phone.objects.values.first { $0.parent == camera && $0.name == "VID_big.mp4" }!.handle
        phone.omittedFromPropList = [missing]
        let outcome = try scan(phone)
        assertExpectedTree(outcome.result.root)
        XCTAssertEqual(outcome.stats.objectInfoRequests, 7) // the 6 small-folder objects plus the omitted one
        XCTAssertEqual(outcome.stats.largeSizeRequests, 1)
    }

    func testUnreadableFolderIsMarkedAndScanContinues() throws {
        let (phone, _, download) = makePhone()
        phone.deniedFolders = [download]
        let outcome = try scan(phone)
        let node = outcome.result.root.children.first { $0.name == "Download" }
        XCTAssertEqual(node?.isReadable, false)
        XCTAssertEqual(outcome.result.progress.unreadableItems, 1)
        XCTAssertEqual(outcome.result.unreadablePaths, ["/Internal shared storage/Download"])
        XCTAssertEqual(outcome.result.root.fileCount, 10)
    }

    func testDuplicateNamesGetDistinctIDs() throws {
        let phone = FakeMTPDevice()
        phone.add("a.txt", size: 1)
        phone.add("a.txt", size: 2)
        let outcome = try scan(phone)
        let ids = outcome.result.root.children.map(\.id)
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertEqual(outcome.result.root.children.map(\.name), ["a.txt", "a.txt"])
        XCTAssertEqual(outcome.result.root.logicalSize, 3)
    }

    func testOddNamesStayInsideTheirFolder() throws {
        let phone = FakeMTPDevice()
        let folder = phone.add("50% off #1?", folder: true)
        phone.add("x/y.txt", in: folder, size: 4)
        let outcome = try scan(phone)
        let child = outcome.result.root.children[0].children[0]
        XCTAssertEqual(child.name, "x/y.txt")
        XCTAssertEqual(child.url.path, "/Internal shared storage/50% off #1?/x∕y.txt")
        XCTAssertTrue(child.id.hasPrefix(outcome.result.root.children[0].id + "/"))
        XCTAssertTrue(outcome.result.root.node(withID: child.id) === child)
    }

    func testCancellation() {
        let (phone, _, _) = makePhone()
        var checks = 0
        XCTAssertThrowsError(try scan(phone, isCancelled: { checks += 1; return checks > 3 })) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testReportsProgress() throws {
        let (phone, _, _) = makePhone()
        var reports: [ScanProgress] = []
        _ = try scan(phone, progress: { reports.append($0) })
        XCTAssertEqual(reports.last?.filesScanned, 11)
        XCTAssertEqual(reports.last?.directoriesScanned, 5)
    }

    func testOtherStoragesAreNotMixedIn() throws {
        let card = MTPStorageInfo(storageID: 0x0002_0001, storageType: 4, maxCapacity: 64_000_000_000,
                                  freeSpaceInBytes: 60_000_000_000, storageDescription: "SD card")
        let phone = FakeMTPDevice(storages: [FakeMTPDevice.internalStorage, card])
        for i in 0..<6 { phone.add("int\(i)", size: 10) }
        for i in 0..<6 { phone.add("sd\(i)", size: 1000, storage: card.storageID) }
        let outcome = try scan(phone)
        XCTAssertEqual(outcome.result.root.logicalSize, 60)
        XCTAssertTrue(card.isRemovable)
    }

    func testSurvivesZeroLengthPacketsAndAlreadyOpenSession() throws {
        let (phone, _, _) = makePhone()
        phone.sendZLPAfterData = true
        phone.sessionAlreadyOpen = true
        assertExpectedTree(try scan(phone).result.root)
    }

    // MARK: MTPConnection

    func testConnectionOpenAndScan() async throws {
        let (phone, _, _) = makePhone()
        let connection = MTPConnection(transport: phone)
        let (info, storages) = try await connection.open()
        XCTAssertEqual(info.displayName, "Pixel 8")
        XCTAssertEqual(storages.map(\.displayName), ["Internal shared storage"])
        let last = ProgressBox()
        let outcome = try await connection.scan(storage: storages[0], deviceKey: "FAKE123") { last.set($0) }
        assertExpectedTree(outcome.result.root)
        XCTAssertEqual(outcome.result.root.url.host, "fake123")
        XCTAssertEqual(last.value?.filesScanned, 11)
        connection.close()
        _ = try? await connection.storages() // drains the queue
        XCTAssertTrue(connection.isClosed)
        XCTAssertTrue(phone.closed)
    }

    func testLockedPhoneHasNoStorages() async throws {
        let phone = FakeMTPDevice()
        phone.locked = true
        let connection = MTPConnection(transport: phone)
        let (_, storages) = try await connection.open()
        XCTAssertTrue(storages.isEmpty)
        phone.locked = false
        let unlocked = try await connection.storages()
        XCTAssertEqual(unlocked.count, 1)
    }

    func testBrokenSessionClosesTheConnection() async throws {
        let phone = FakeMTPDevice()
        let connection = MTPConnection(transport: phone)
        _ = try await connection.open()
        phone.close() // unplugged
        do {
            _ = try await connection.storages()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? MTPError, .deviceDisconnected)
        }
        XCTAssertTrue(connection.isClosed)
        do {
            _ = try await connection.storages()
            XCTFail("expected notConnected")
        } catch {
            XCTAssertEqual(error as? MTPError, .notConnected)
        }
    }

    func testCancellingTheTaskStopsAScan() async throws {
        let phone = FakeMTPDevice()
        for f in 0..<200 {
            let folder = phone.add("f\(f)", folder: true)
            phone.add("x", in: folder, size: 1)
        }
        let connection = MTPConnection(transport: phone)
        let (_, storages) = try await connection.open()
        let task = Task { try await connection.scan(storage: storages[0], deviceKey: "k") }
        task.cancel()
        do {
            _ = try await task.value
            // Finishing before the cancel landed is acceptable on a fast machine.
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testLocationURL() {
        let url = MTPLocation.url(deviceKey: "R58N 12/AB", storage: FakeMTPDevice.internalStorage)
        XCTAssertEqual(url.scheme, "macdiskmap-mtp")
        XCTAssertEqual(url.host, "r58n-12-ab")
        XCTAssertEqual(url.path, "/Internal shared storage")
        XCTAssertFalse(url.isFileURL)
        XCTAssertTrue(MTPLocation.isMTP(url))
        XCTAssertFalse(MTPLocation.isMTP(URL(fileURLWithPath: "/tmp")))
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ScanProgress?
    func set(_ p: ScanProgress) { lock.lock(); stored = p; lock.unlock() }
    var value: ScanProgress? { lock.lock(); defer { lock.unlock() }; return stored }
}
