import XCTest
@testable import MacDiskMapKit

final class DateMatchTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_700_000_000)

    func testToleranceOfTwoSeconds() {
        XCTAssertTrue(CompareOptions.datesMatch(t, t.addingTimeInterval(2), tolerance: 2, ignoreHourTimezoneOffsets: false))
        XCTAssertFalse(CompareOptions.datesMatch(t, t.addingTimeInterval(2.5), tolerance: 2, ignoreHourTimezoneOffsets: false))
    }

    func testWholeHourTimezoneOffsetsAreIgnored() {
        for hours in [1, 2, 3, 7, 10, 14] {
            let other = t.addingTimeInterval(TimeInterval(hours * 3600) + 1) // 1 s into the next hour, still within 2 s of exact
            XCTAssertTrue(CompareOptions.datesMatch(t, t.addingTimeInterval(TimeInterval(hours * 3600)),
                                                    tolerance: 2, ignoreHourTimezoneOffsets: true), "\(hours)h")
            XCTAssertTrue(CompareOptions.datesMatch(t, other, tolerance: 2, ignoreHourTimezoneOffsets: true), "\(hours)h + 1s")
        }
        XCTAssertFalse(CompareOptions.datesMatch(t, t.addingTimeInterval(15 * 3600), tolerance: 2, ignoreHourTimezoneOffsets: true),
                       "15 hours is not a typical zone offset")
        XCTAssertFalse(CompareOptions.datesMatch(t, t.addingTimeInterval(3600 + 30), tolerance: 2, ignoreHourTimezoneOffsets: true),
                       "half a minute past the hour is a real date difference")
    }

    func testHourOffsetCanBeTurnedOff() {
        XCTAssertFalse(CompareOptions.datesMatch(t, t.addingTimeInterval(3600), tolerance: 2, ignoreHourTimezoneOffsets: false))
    }

    func testComparerTreatsHourOffsetAsIdenticalWhenDatesAreOn() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("datecmp-\(UUID().uuidString)")
        let left = dir.appendingPathComponent("l")
        let right = dir.appendingPathComponent("r")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = left.appendingPathComponent("f.txt")
        let b = right.appendingPathComponent("f.txt")
        try Data("hello".utf8).write(to: a)
        try Data("hello".utf8).write(to: b)
        try FileManager.default.setAttributes([.modificationDate: t], ofItemAtPath: a.path)
        try FileManager.default.setAttributes([.modificationDate: t.addingTimeInterval(2 * 3600)], ofItemAtPath: b.path)

        var byDate = CompareOptions(mode: .sizeAndDate)
        let dated = try await FolderComparer().compare(left: left, right: right, options: byDate)
        XCTAssertEqual(dated.root.children.first { $0.name == "f.txt" }?.status, .identical)

        byDate.ignoreHourTimezoneOffsets = false
        let strict = try await FolderComparer().compare(left: left, right: right, options: byDate)
        XCTAssertEqual(strict.root.children.first { $0.name == "f.txt" }?.status, .differentDate)

        let bySize = try await FolderComparer().compare(left: left, right: right, options: CompareOptions(mode: .size))
        XCTAssertEqual(bySize.root.children.first { $0.name == "f.txt" }?.status, .identical)
        XCTAssertEqual(bySize.summary.differenceCount, 0)
    }

    func testModeTogglesFlags() {
        var options = CompareOptions()
        options.mode = .size
        XCTAssertFalse(options.compareDates)
        XCTAssertFalse(options.compareContents)
        options.mode = .contents
        XCTAssertTrue(options.compareContents)
        XCTAssertEqual(options.mode, .contents)
        options.mode = .sizeAndDate
        XCTAssertTrue(options.compareDates)
        XCTAssertFalse(options.compareContents)
    }
}

final class FileNodeEditTests: XCTestCase {
    func tree() async throws -> (root: FileNode, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("treeedit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: dir.appendingPathComponent("photos/a.jpg"))
        try Data(repeating: 2, count: 40).write(to: dir.appendingPathComponent("photos/b.jpg"))
        try Data(repeating: 3, count: 10).write(to: dir.appendingPathComponent("root.txt"))
        let root = try await DiskScanner().scan(root: dir).root
        return (root, dir)
    }

    func testDetachUpdatesTotalsUpTheTree() async throws {
        let (root, dir) = try await tree()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(root.logicalSize, 150)
        XCTAssertEqual(root.fileCount, 3)
        let a = try XCTUnwrap(root.node(atRelativePath: "photos/a.jpg"))
        XCTAssertTrue(try XCTUnwrap(a.parent).detach(child: a))
        XCTAssertEqual(root.logicalSize, 50)
        XCTAssertEqual(root.fileCount, 2)
        XCTAssertEqual(root.node(atRelativePath: "photos")?.fileCount, 1)
        XCTAssertNil(root.node(atRelativePath: "photos/a.jpg"))
    }

    func testDetachRelativePathAndAdopt() async throws {
        let (root, dir) = try await tree()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNotNil(root.detach(relativePath: "root.txt"))
        XCTAssertEqual(root.fileCount, 2)
        let fresh = try Data(repeating: 9, count: 7)
        let url = dir.appendingPathComponent("new.txt")
        try fresh.write(to: url)
        let node = try FileNode.readLocal(url: url)
        root.adopt(node, sort: FileNodeSort(field: .name, ascending: true), mode: .logical)
        XCTAssertEqual(root.node(atRelativePath: "new.txt")?.ownLogicalSize, 7)
        XCTAssertEqual(root.logicalSize, 147)
    }

    func testPlaceCreatesMissingFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("place-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = try FileNode.readLocal(url: dir)
        let fileDir = dir.appendingPathComponent("deep/in")
        try FileManager.default.createDirectory(at: fileDir, withIntermediateDirectories: true)
        let file = fileDir.appendingPathComponent("z.txt")
        try Data("z".utf8).write(to: file)
        root.place(try FileNode.readLocal(url: file), atRelativePath: "deep/in/z.txt",
                   sort: FileNodeSort(field: .name, ascending: true), mode: .logical)
        XCTAssertEqual(root.node(atRelativePath: "deep/in/z.txt")?.ownLogicalSize, 1)
        XCTAssertEqual(root.fileCount, 1)
        XCTAssertEqual(root.folderCount, 2)
    }
}

final class DeletionPlannerTests: TransferTestCase {
    func testPlanSkipsChildrenOfASelectedFolder() async throws {
        try write(left, "d/a.txt", "AAAA")
        try write(left, "d/b.txt", "B")
        try write(left, "c.txt", "C")
        let root = try await DiskScanner().scan(root: left).root
        func n(_ p: String) -> FileNode { root.node(atRelativePath: p)! }
        let plan = DeletionPlanner.plan(nodes: [n("d/a.txt"), n("d"), n("c.txt")], isPhone: false)
        XCTAssertEqual(Set(plan.items.map(\.id)), ["d", "c.txt"])
        XCTAssertEqual(plan.folderCount, 1)
        XCTAssertEqual(plan.fileCount, 1)
        XCTAssertEqual(plan.totalBytes, 4 + 1 + 1) // folder displaySize is subtree 5 + file 1
    }

    func testComparePlanTakesOneSideOnly() async throws {
        try write(left, "onlyL.txt", "L")
        try write(right, "onlyR.txt", "R")
        try write(left, "both.txt", "LL")
        try write(right, "both.txt", "RR")
        let result = try await compare()
        let plan = DeletionPlanner.plan(nodes: result.root.children, takeLeft: true, isPhone: false)
        XCTAssertEqual(Set(plan.items.map(\.id)), ["onlyL.txt", "both.txt"])
        let rightPlan = DeletionPlanner.plan(nodes: result.root.children, takeLeft: false, isPhone: true)
        XCTAssertEqual(Set(rightPlan.items.map(\.id)), ["onlyR.txt", "both.txt"])
        XCTAssertEqual(rightPlan.phoneCount, 2)
    }

    func testMacDeleteGoesThroughTrashAndPatchesTheTree() async throws {
        try write(left, "keep.txt", "K")
        try write(left, "gone/a.txt", "AAAA")
        let root = try await DiskScanner().scan(root: left).root
        let plan = DeletionPlanner.plan(nodes: [root.node(atRelativePath: "gone")!], isPhone: false)
        let endpoint = LocalTransferEndpoint(root: left, trash: { [unowned self] in try self.trash($0) })
        let report = DeletionEngine(endpoint: endpoint).run(plan: plan)
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertEqual(report.removed, 1)
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["gone"])
        XCTAssertFalse(exists(left, "gone/a.txt"))
        XCTAssertTrue(exists(left, "keep.txt"))
        _ = root.detach(relativePath: "gone")
        XCTAssertEqual(root.fileCount, 1)
        XCTAssertEqual(root.logicalSize, 1)
    }
}

final class FolderRefreshTests: XCTestCase {
    func testRefreshAddsNewObjectsKeepsFolderSubtreesAndDropsDeletedOnes() throws {
        let phone = FakeMTPDevice()
        let docs = phone.add("Docs", folder: true)
        let year = phone.add("2024", in: docs, folder: true)
        let report = phone.add("report.txt", in: year, size: 8)
        phone.add("root.txt", size: 3)
        let session = MTPSession(transport: phone)
        _ = try session.getDeviceInfo()
        try session.openSession()
        let storage = try session.getStorageInfo(try session.getStorageIDs()[0])
        let root = try MTPScanner().scan(session: session, deviceInfo: try session.getDeviceInfo(), storage: storage,
                                         rootURL: MTPLocation.url(deviceKey: "F", storage: storage)).result.root
        XCTAssertEqual(root.fileCount, 2)

        // Add a file at the root and in Docs; delete root.txt.
        phone.add("new.txt", size: 5)
        phone.add("notes.txt", in: docs, size: 2)
        phone.objects[phone.objects.first(where: { $0.value.name == "root.txt" })!.key] = nil

        try MTPScanner().refreshChildren(of: root, handle: MTPHandle.root, session: session, storage: storage)
        XCTAssertNotNil(root.node(atRelativePath: "new.txt"))
        XCTAssertNil(root.node(atRelativePath: "root.txt"))
        // Docs/2024/report.txt must still be there without a full walk.
        XCTAssertEqual(root.node(atRelativePath: "Docs/2024/report.txt")?.inode, UInt64(report))
        XCTAssertEqual(root.node(atRelativePath: "Docs")?.inode, UInt64(docs))
        XCTAssertNil(root.node(atRelativePath: "Docs/notes.txt"), "only the root was refreshed")
        XCTAssertEqual(root.logicalSize, 8 + 5) // report kept + new.txt; root.txt gone; notes not visible yet

        try MTPScanner().refreshChildren(of: root.node(atRelativePath: "Docs")!, handle: docs, session: session, storage: storage)
        XCTAssertEqual(root.node(atRelativePath: "Docs/notes.txt")?.ownLogicalSize, 2)
        XCTAssertEqual(root.node(atRelativePath: "Docs/2024")?.inode, UInt64(year))
        XCTAssertEqual(root.logicalSize, 8 + 5 + 2)
    }
}

final class CompareNodePatchTests: XCTestCase {
    func testDroppingOneSidePromotesTheRowAndUpdatesFolderTotals() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cnpatch-\(UUID().uuidString)")
        let left = dir.appendingPathComponent("l")
        let right = dir.appendingPathComponent("r")
        try FileManager.default.createDirectory(at: left.appendingPathComponent("d"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right.appendingPathComponent("d"), withIntermediateDirectories: true)
        try Data("AAA".utf8).write(to: left.appendingPathComponent("d/a.txt"))
        try Data("AAA".utf8).write(to: right.appendingPathComponent("d/a.txt"))
        try Data("BB".utf8).write(to: left.appendingPathComponent("d/b.txt"))
        defer { try? FileManager.default.removeItem(at: dir) }
        let leftTree = try await DiskScanner().scan(root: left).root
        let rightTree = try await DiskScanner().scan(root: right).root
        let result = try await FolderComparer().compare(leftTree: leftTree, rightTree: rightTree, options: CompareOptions(mode: .size))
        XCTAssertEqual(result.root.left?.itemCount, 3) // d + a + b
        // a.txt is on both sides: dropping the left copy leaves it only on the right.
        result.root.drop(relativePath: "d/a.txt", left: true)
        XCTAssertEqual(result.root.node(atRelativePath: "d/a.txt")?.status, .onlyInRight)
        XCTAssertEqual(result.root.node(atRelativePath: "d")?.status, .folderWithDifferences)
        // b.txt is only on the left: dropping the left copy removes the row.
        result.root.drop(relativePath: "d/b.txt", left: true)
        XCTAssertNil(result.root.node(atRelativePath: "d/b.txt"))
        result.root.drop(relativePath: "d/a.txt", left: false)
        XCTAssertNil(result.root.node(atRelativePath: "d/a.txt"))
        XCTAssertEqual(result.root.right?.itemCount, 1) // the folder d, now empty
    }
}
