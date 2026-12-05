import XCTest
@testable import MacDiskMapKit

/// Transfers between a fake Android phone and a folder on the Mac, through the same engine the app uses.
final class PhoneTransferTests: TransferTestCase {
    let storageID: UInt32 = 0x0001_0001
    var phone: FakeMTPDevice!
    var session: MTPSession!
    var storage: MTPStorageInfo!

    override func setUpWithError() throws {
        try super.setUpWithError()
        phone = FakeMTPDevice()
        session = MTPSession(transport: phone)
    }

    private func connect() throws {
        let info = try session.getDeviceInfo()
        try session.openSession()
        storage = try session.getStorageInfo(try session.getStorageIDs()[0])
        _ = info
    }

    private func scanPhone() throws -> FileNode {
        try MTPScanner().scan(session: session, deviceInfo: try session.getDeviceInfo(), storage: storage,
                              rootURL: MTPLocation.url(deviceKey: "FAKE", storage: storage)).result.root
    }

    /// Compares the phone (left) with the Mac folder `right` (right), scanning both fresh.
    private func compareTrees() async throws -> CompareResult {
        let phoneRoot = try scanPhone()
        let macRoot = try await DiskScanner().scan(root: right).root
        return try await FolderComparer().compare(leftTree: phoneRoot, rightTree: macRoot)
    }

    private func engine(_ kind: TransferKind, from direction: TransferDirection) -> (TransferEngine, PhoneTransferEndpoint) {
        let p = PhoneTransferEndpoint(session: session, storageID: storageID)
        let mac = LocalTransferEndpoint(root: right, trash: { [unowned self] in try self.trash($0) })
        return (direction == .leftToRight ? TransferEngine(kind: kind, source: p, target: mac)
                                          : TransferEngine(kind: kind, source: mac, target: p), p)
    }

    private func objects(named name: String) -> [FakeMTPDevice.Object] { phone.objects.values.filter { $0.name == name } }

    // MARK: Phone → Mac

    func testCopyFolderFromPhoneToMac() async throws {
        let dcim = phone.add("DCIM", folder: true)
        let camera = phone.add("Camera", in: dcim, folder: true)
        let a = phone.add("IMG_1.jpg", in: camera, size: 250_000)
        phone.add("IMG_2.jpg", in: camera, size: 10)
        try connect()
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "DCIM")], direction: .leftToRight, kind: .copy)
        let (engine, _) = engine(.copy, from: .leftToRight)
        var last = TransferProgress()
        let report = engine.run(plan: plan, resolutions: [:], progress: { last = $0 })

        XCTAssertTrue(report.succeeded, "\(report.failures)")
        let got = try Data(contentsOf: right.appendingPathComponent("DCIM/Camera/IMG_1.jpg"))
        XCTAssertEqual([UInt8](got), FakeMTPDevice.pattern(size: 250_000))
        XCTAssertEqual(report.filesCopied, 2)
        XCTAssertNotNil(phone.objects[a], "a copy leaves the phone alone")
        XCTAssertEqual(last.bytesDone, 250_010)
        XCTAssertEqual(last.bytesTotal, 250_010)
        let partials = try FileManager.default.contentsOfDirectory(atPath: right.appendingPathComponent("DCIM/Camera").path)
        XCTAssertEqual(Set(partials), ["IMG_1.jpg", "IMG_2.jpg"])
    }

    func testMoveFromPhoneDeletesOnlyAfterVerifiedCopyAndTidiesEmptyFolders() async throws {
        let dcim = phone.add("DCIM", folder: true)
        let camera = phone.add("Camera", in: dcim, folder: true)
        let a = phone.add("IMG_1.jpg", in: camera, size: 4_000)
        let b = phone.add("IMG_2.jpg", in: camera, size: 5_000)
        try connect()
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "DCIM")], direction: .leftToRight, kind: .move)
        let (engine, _) = engine(.move, from: .leftToRight)
        let report = engine.run(plan: plan, resolutions: [:])

        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertEqual(FileManager.default.contents(atPath: right.appendingPathComponent("DCIM/Camera/IMG_2.jpg").path).map { [UInt8]($0) },
                       FakeMTPDevice.pattern(size: 5_000))
        XCTAssertNil(phone.objects[a])
        XCTAssertNil(phone.objects[b])
        XCTAssertNil(phone.objects[camera], "emptied folder removed")
        XCTAssertNil(phone.objects[dcim])
        XCTAssertGreaterThanOrEqual(phone.count(MTPOperation.deleteObject), 3)
    }

    func testPhoneFileChangedSinceTheScanIsNotCopiedOrDeleted() async throws {
        let h = phone.add("a.bin", size: 1_000)
        try connect()
        let result = try await compareTrees()
        phone.objects[h]?.size = 2_000 // edited on the phone after the scan
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.bin")], direction: .leftToRight, kind: .move)
        let (engine, _) = engine(.move, from: .leftToRight)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.failures[0].message.contains("changed since"), report.failures[0].message)
        XCTAssertNotNil(phone.objects[h])
        XCTAssertFalse(exists(right, "a.bin"))
    }

    func testPhoneFileDeletedSinceTheScanIsReported() async throws {
        let h = phone.add("a.bin", size: 1_000)
        try connect()
        let result = try await compareTrees()
        phone.objects[h] = nil
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.bin")], direction: .leftToRight, kind: .copy)
        let (engine, _) = engine(.copy, from: .leftToRight)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertFalse(exists(right, "a.bin"))
    }

    func testPhoneToMacReplaceTrashesMacFile() async throws {
        phone.add("a.txt", size: 3_000)
        try connect()
        try write(right, "a.txt", "tiny local")
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.txt")], direction: .leftToRight, kind: .copy)
        XCTAssertEqual(plan.conflicts.count, 1)
        let (engine, _) = engine(.copy, from: .leftToRight)
        let report = engine.run(plan: plan, resolutions: ["a.txt": .replace])
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertEqual(try Data(contentsOf: right.appendingPathComponent("a.txt")).count, 3_000)
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["a.txt"])
    }

    // MARK: Mac → phone

    func testCopyFolderFromMacToPhone() async throws {
        let existing = phone.add("Backup", folder: true)
        try connect()
        try write(right, "Backup/one.txt", "hello phone")
        try write(right, "Backup/Sub/two.txt", "two")
        try FileManager.default.createDirectory(at: right.appendingPathComponent("Backup/EmptyDir"), withIntermediateDirectories: true)
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "Backup")], direction: .rightToLeft, kind: .copy)
        let (engine, _) = engine(.copy, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: [:])

        XCTAssertTrue(report.succeeded, "\(report.failures)")
        let one = try XCTUnwrap(objects(named: "one.txt").first)
        XCTAssertEqual(one.parent, existing, "went into the folder that was already there")
        XCTAssertEqual(phone.bytes(of: one.handle), Array("hello phone".utf8))
        let sub = try XCTUnwrap(objects(named: "Sub").first)
        XCTAssertTrue(sub.isFolder)
        XCTAssertEqual(sub.parent, existing)
        XCTAssertEqual(try XCTUnwrap(objects(named: "two.txt").first).parent, sub.handle)
        XCTAssertTrue(try XCTUnwrap(objects(named: "EmptyDir").first).isFolder)
        XCTAssertTrue(exists(right, "Backup/one.txt"), "a copy leaves the Mac file")
    }

    func testCopyingAFileFromAFolderThePhoneLacksCreatesThatFolderOnThePhone() async throws {
        try connect()
        try write(right, "Docs/2024/report.txt", "report")
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "Docs/2024/report.txt")], direction: .rightToLeft, kind: .copy)
        let (engine, _) = engine(.copy, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        let docs = try XCTUnwrap(objects(named: "Docs").first)
        let year = try XCTUnwrap(objects(named: "2024").first)
        XCTAssertEqual(year.parent, docs.handle)
        XCTAssertEqual(try XCTUnwrap(objects(named: "report.txt").first).parent, year.handle)
    }

    func testCopyToPhoneStorageRoot() async throws {
        try connect()
        try write(right, "top.txt", "at the top")
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "top.txt")], direction: .rightToLeft, kind: .copy)
        let (engine, _) = engine(.copy, from: .rightToLeft)
        XCTAssertTrue(engine.run(plan: plan, resolutions: [:]).succeeded)
        XCTAssertEqual(try XCTUnwrap(objects(named: "top.txt").first).parent, 0)
    }

    func testMoveToPhoneTrashesMacFileOnlyAfterVerification() async throws {
        try connect()
        try write(right, "m/a.txt", "payload")
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "m")], direction: .rightToLeft, kind: .move)
        let (engine, _) = engine(.move, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertEqual(phone.bytes(of: try XCTUnwrap(objects(named: "a.txt").first).handle), Array("payload".utf8))
        XCTAssertFalse(exists(right, "m/a.txt"))
        XCTAssertEqual(trashed.map(\.lastPathComponent).sorted(), ["a.txt", "m"])
    }

    func testPhoneKeepingOnlyAShortFileFailsTheMoveAndKeepsTheMacFile() async throws {
        try connect()
        try write(right, "a.txt", "0123456789")
        let result = try await compareTrees()
        phone.truncateStoredBytes = 4
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.txt")], direction: .rightToLeft, kind: .move)
        let (engine, _) = engine(.move, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(read(right, "a.txt"), "0123456789", "the source stays")
        XCTAssertTrue(trashed.isEmpty)
        XCTAssertTrue(objects(named: "a.txt").isEmpty, "the short copy was removed from the phone")
    }

    func testMacToPhoneReplaceDeletesTheOldPhoneFileAndKeepBothAddsACopy() async throws {
        let old = phone.add("a.txt", size: 5)
        let old2 = phone.add("b.txt", size: 5)
        try connect()
        try write(right, "a.txt", "replacement file")
        try write(right, "b.txt", "second file here")
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.txt"), node(result.root, "b.txt")], direction: .rightToLeft, kind: .copy)
        XCTAssertEqual(plan.conflicts.count, 2)
        let (engine, _) = engine(.copy, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: ["a.txt": .replace, "b.txt": .keepBoth])
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertNil(phone.objects[old], "replaced")
        XCTAssertNotNil(phone.objects[old2], "kept")
        XCTAssertEqual(objects(named: "a.txt").count, 1)
        XCTAssertEqual(phone.bytes(of: objects(named: "a.txt")[0].handle), Array("replacement file".utf8))
        XCTAssertEqual(objects(named: "b copy.txt").count, 1)
    }

    func testUnansweredConflictOnPhoneIsSkipped() async throws {
        let old = phone.add("a.txt", size: 5)
        try connect()
        try write(right, "a.txt", "replacement file")
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.txt")], direction: .rightToLeft, kind: .copy)
        let (engine, _) = engine(.copy, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertEqual(report.skipped, ["a.txt"])
        XCTAssertNotNil(phone.objects[old])
        XCTAssertEqual(phone.count(MTPOperation.deleteObject), 0)
    }

    func testPhoneRefusingAnUploadIsReportedAndOtherFilesStillGo() async throws {
        try connect()
        try write(right, "a.txt", "one")
        try write(right, "b.txt", "two")
        let result = try await compareTrees()
        phone.sendObjectInfoErrorCode = MTPResponseCode.storeFull
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a.txt"), node(result.root, "b.txt")], direction: .rightToLeft, kind: .move)
        let (engine, _) = engine(.move, from: .rightToLeft)
        let report = engine.run(plan: plan, resolutions: [:])
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertTrue(report.failures[0].message.contains("Store Full"))
        XCTAssertTrue(exists(right, "a.txt"))
        XCTAssertTrue(exists(right, "b.txt"))
    }

    func testConnectionRunsTransferOnItsQueue() async throws {
        try connect()
        try write(right, "q.txt", "queued")
        let connection = MTPConnection(transport: phone)
        _ = try await connection.open()
        let result = try await compareTrees()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "q.txt")], direction: .rightToLeft, kind: .copy)
        let mac = LocalTransferEndpoint(root: right)
        let id = storageID
        let report = try await connection.withPhoneEndpoints(storageIDs: [id]) { endpoints, isCancelled in
            TransferEngine(kind: .copy, source: mac, target: endpoints[id]!).run(plan: plan, resolutions: [:], isCancelled: isCancelled)
        }
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertEqual(objects(named: "q.txt").count, 1)
    }
}
