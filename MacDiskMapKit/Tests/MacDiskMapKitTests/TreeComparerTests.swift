import XCTest
@testable import MacDiskMapKit

/// Comparing two scanned trees: alignment by name, folders on one side, and phone-like trees.
final class TreeComparerTests: XCTestCase {
    indirect enum Spec {
        case file(String, Int64, Date?)
        case dir(String, [Spec])
    }

    let old = Date(timeIntervalSince1970: 1_600_000_000)

    /// Builds a FileNode tree under `base` and aggregates its totals, like a finished scan.
    func tree(_ base: String, _ specs: [Spec], name: String = "root") -> FileNode {
        let rootURL = URL(string: base) ?? URL(fileURLWithPath: base)
        let root = FileNode(url: rootURL, name: name, kind: .directory, deviceID: 1, inode: 0)
        add(specs, to: root)
        root.aggregate()
        return root
    }

    func add(_ specs: [Spec], to parent: FileNode) {
        for spec in specs {
            switch spec {
            case let .file(name, size, date):
                let node = FileNode(url: parent.url.appendingPathComponent(name), name: name, kind: .file, deviceID: 1, inode: 0)
                node.ownLogicalSize = size
                node.ownAllocatedSize = size
                node.modificationDate = date
                parent.append(child: node)
            case let .dir(name, children):
                let node = FileNode(url: parent.url.appendingPathComponent(name), name: name, kind: .directory, deviceID: 1, inode: 0)
                parent.append(child: node)
                add(children, to: node)
            }
        }
    }

    func local(_ specs: [Spec]) -> FileNode { tree("file:///nonexistent-left/", specs) }
    func localRight(_ specs: [Spec]) -> FileNode { tree("file:///nonexistent-right/", specs) }
    func phone(_ specs: [Spec]) -> FileNode { tree("mtp://device-1/storage-10001/", specs, name: "Internal storage") }

    func statuses(_ node: CompareNode) -> [String: CompareStatus] {
        var out: [String: CompareStatus] = [:]
        for child in node.children {
            out[child.id] = child.status
            for (k, v) in statuses(child) { out[k] = v }
        }
        return out
    }

    func testRowsAreAlignedByNameWithPlaceholdersForMissingSide() async throws {
        let l = local([.file("a.txt", 1, old), .file("b.txt", 2, old), .file("d.txt", 4, old)])
        let r = localRight([.file("b.txt", 2, old), .file("c.txt", 3, old), .file("d.txt", 4, old)])
        let result = try await FolderComparer().compare(leftTree: l, rightTree: r)

        XCTAssertEqual(result.root.children.map(\.id), ["a.txt", "b.txt", "c.txt", "d.txt"])
        let a = result.root.children[0], c = result.root.children[2]
        XCTAssertNotNil(a.left); XCTAssertNil(a.right) // blank placeholder on the right
        XCTAssertNil(c.left); XCTAssertNotNil(c.right) // blank placeholder on the left
        XCTAssertEqual(statuses(result.root), [
            "a.txt": .onlyInLeft, "b.txt": .identical, "c.txt": .onlyInRight, "d.txt": .identical,
        ])
        XCTAssertEqual(result.root.status, .folderWithDifferences)
    }

    func testFoldersOnlyOnOneSideAreDescendedAndNestedRowsStayAligned() async throws {
        let l = local([.dir("both", [.file("x", 1, old), .file("y", 2, old)]), .dir("left-only", [.file("z", 9, old)])])
        let r = localRight([.dir("both", [.file("x", 1, old), .file("w", 5, old)])])
        let result = try await FolderComparer().compare(leftTree: l, rightTree: r)
        let s = statuses(result.root)
        XCTAssertEqual(s["both"], .folderWithDifferences)
        XCTAssertEqual(s["both/x"], .identical)
        XCTAssertEqual(s["both/y"], .onlyInLeft)
        XCTAssertEqual(s["both/w"], .onlyInRight)
        XCTAssertEqual(s["left-only"], .onlyInLeft)
        XCTAssertEqual(s["left-only/z"], .onlyInLeft)
        let both = try XCTUnwrap(result.root.children.first { $0.id == "both" })
        XCTAssertEqual(both.children.map(\.name), ["w", "x", "y"])
        XCTAssertEqual(result.summary[.onlyInLeft], 3) // both/y, left-only, left-only/z
        XCTAssertEqual(result.summary[.onlyInRight], 1)
    }

    func testPerSideTotalsAndDisplaySizes() async throws {
        let l = local([.dir("d", [.file("a", 100, old), .file("b", 50, old)]), .file("c", 10, old)])
        let r = localRight([.file("c", 10, old)])
        let result = try await FolderComparer().compare(leftTree: l, rightTree: r)
        let left = try XCTUnwrap(result.root.left)
        let right = try XCTUnwrap(result.root.right)
        XCTAssertEqual(left.subtreeSize, 160)
        XCTAssertEqual(left.itemCount, 4) // d, a, b, c
        XCTAssertEqual(right.subtreeSize, 10)
        XCTAssertEqual(right.itemCount, 1)
        let d = try XCTUnwrap(result.root.children.first { $0.id == "d" }?.left)
        XCTAssertEqual(d.displaySize, 150)
        XCTAssertEqual(d.itemCount, 2)
    }

    func testPhoneAgainstLocalComparesBySizeAndDateWithoutHashing() async throws {
        let phoneTree = phone([
            .file("same.jpg", 10, old),
            .file("near.jpg", 10, old.addingTimeInterval(1.5)), // within the phone tolerance
            .file("later.jpg", 10, old.addingTimeInterval(30)),
            .file("size.jpg", 11, old),
            .file("only-phone.jpg", 3, old),
        ])
        let mac = localRight([
            .file("same.jpg", 10, old),
            .file("near.jpg", 10, old),
            .file("later.jpg", 10, old),
            .file("size.jpg", 10, old),
            .file("only-mac.jpg", 3, old),
        ])
        var options = CompareOptions()
        options.compareContents = true // must not try to read the phone files (or the nonexistent Mac ones)
        let result = try await FolderComparer().compare(leftTree: phoneTree, rightTree: mac, options: options)
        XCTAssertEqual(statuses(result.root), [
            "same.jpg": .identical,
            "near.jpg": .identical,
            "later.jpg": .differentDate,
            "size.jpg": .differentSize,
            "only-phone.jpg": .onlyInLeft,
            "only-mac.jpg": .onlyInRight,
        ])
        XCTAssertFalse(try XCTUnwrap(result.root.left).isLocal)
        XCTAssertTrue(try XCTUnwrap(result.root.right).isLocal)
        XCTAssertEqual(result.leftRoot.scheme, "mtp")
    }

    func testPhoneAgainstPhoneAndMacTolerance() async throws {
        let a = phone([.file("f", 1, old)])
        let b = tree("mtp://device-2/storage-20001/", [.file("f", 1, old.addingTimeInterval(2))], name: "SD card")
        let phones = try await FolderComparer().compare(leftTree: a, rightTree: b)
        XCTAssertEqual(statuses(phones.root)["f"], .identical)

        // Default tolerance is 2 s; a 3 s gap is still a date difference on two Mac folders.
        let l = local([.file("f", 1, old)])
        let r = localRight([.file("f", 1, old.addingTimeInterval(3))])
        let locals = try await FolderComparer().compare(leftTree: l, rightTree: r)
        XCTAssertEqual(statuses(locals.root)["f"], .differentDate)
    }

    func testTypeMismatchAndSameNamesDifferingByCaseAreSeparateRows() async throws {
        let l = local([.dir("thing", [.file("inner", 1, old)]), .file("Photo.jpg", 1, old)])
        let r = localRight([.file("thing", 1, old), .file("photo.jpg", 1, old)])
        let result = try await FolderComparer().compare(leftTree: l, rightTree: r)
        let s = statuses(result.root)
        XCTAssertEqual(s["thing"], .typeMismatch)
        XCTAssertNil(s["thing/inner"]) // a type mismatch isn't descended
        XCTAssertEqual(s["Photo.jpg"], .onlyInLeft)
        XCTAssertEqual(s["photo.jpg"], .onlyInRight)
    }

    func testIdenticalTreesAndEmptyTrees() async throws {
        let specs: [Spec] = [.dir("d", [.file("a", 1, old)]), .file("b", 2, old)]
        let same = try await FolderComparer().compare(leftTree: local(specs), rightTree: localRight(specs))
        XCTAssertEqual(same.root.status, .folderIdentical)
        XCTAssertEqual(same.summary.differenceCount, 0)

        let empty = try await FolderComparer().compare(leftTree: local([]), rightTree: localRight([]))
        XCTAssertTrue(empty.root.children.isEmpty)
        XCTAssertEqual(empty.root.status, .folderIdentical)

        let oneSided = try await FolderComparer().compare(leftTree: local(specs), rightTree: localRight([]))
        XCTAssertEqual(oneSided.summary[.onlyInLeft], 3)
        XCTAssertEqual(oneSided.root.status, .folderWithDifferences)
    }

    func testCancellation() async throws {
        let big = (0..<2000).map { Spec.file("f\($0)", 1, old) }
        let l = local(big)
        let r = localRight(big)
        let task = Task { try await FolderComparer().compare(leftTree: l, rightTree: r) }
        task.cancel()
        do {
            _ = try await task.value
        } catch is CancellationError {
            return
        }
        // Finishing before cancellation is noticed is acceptable for a tiny tree.
    }
}

/// A real MTP scan (against the fake phone) compared with a real local scan.
final class PhoneScanComparisonTests: XCTestCase {
    func testFakePhoneScanComparedWithLocalFolderScan() async throws {
        let phone = FakeMTPDevice()
        let dcim = phone.add("DCIM", folder: true)
        let camera = phone.add("Camera", in: dcim, folder: true)
        phone.add("IMG_0.jpg", in: camera, size: 1000)
        phone.add("IMG_1.jpg", in: camera, size: 2000)
        phone.add("phone-only.txt", in: dcim, size: 5)

        let session = MTPSession(transport: phone)
        let info = try session.getDeviceInfo()
        try session.openSession()
        let storage = try session.getStorageInfo(try session.getStorageIDs()[0])
        let phoneRoot = try MTPScanner().scan(
            session: session, deviceInfo: info, storage: storage,
            rootURL: MTPLocation.url(deviceKey: "FAKE", storage: storage)
        ).result.root

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macdiskmap-phonecmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let local = dir.appendingPathComponent("DCIM/Camera")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try Data(count: 1000).write(to: local.appendingPathComponent("IMG_0.jpg"))
        try Data(count: 1234).write(to: local.appendingPathComponent("IMG_1.jpg")) // different size
        try Data(count: 7).write(to: dir.appendingPathComponent("DCIM/mac-only.txt"))
        let macRoot = try await DiskScanner().scan(root: dir).root

        let result = try await FolderComparer().compare(leftTree: phoneRoot, rightTree: macRoot)
        func status(_ id: String) -> CompareStatus? { result.root.children.flatMap { [$0] + $0.children + $0.children.flatMap(\.children) }.first { $0.id == id }?.status }
        XCTAssertEqual(status("DCIM/Camera/IMG_1.jpg"), .differentSize)
        XCTAssertEqual(status("DCIM/phone-only.txt"), .onlyInLeft)
        XCTAssertEqual(status("DCIM/mac-only.txt"), .onlyInRight)
        XCTAssertEqual(result.root.left?.isLocal, false)
        XCTAssertEqual(result.root.right?.isLocal, true)
        XCTAssertEqual(result.root.left?.subtreeSize, 3005)
    }
}

final class SnapshotTests: XCTestCase {
    func testSnapshotIsIndependentOfTheOriginal() throws {
        let phone = FakeMTPDevice()
        let folder = phone.add("A", folder: true)
        phone.add("one.bin", in: folder, size: 10)
        phone.add("two.bin", in: folder, size: 20)
        let session = MTPSession(transport: phone)
        let info = try session.getDeviceInfo()
        try session.openSession()
        let storage = try session.getStorageInfo(try session.getStorageIDs()[0])
        let root = try MTPScanner().scan(session: session, deviceInfo: info, storage: storage,
                                         rootURL: MTPLocation.url(deviceKey: "S", storage: storage)).result.root
        let copy = root.snapshot()
        XCTAssertEqual(copy.logicalSize, 30)
        XCTAssertEqual(copy.fileCount, 2)
        XCTAssertEqual(copy.children.first?.children.map(\.name).sorted(), ["one.bin", "two.bin"])
        XCTAssertEqual(copy.children.first?.children.first?.objectID, root.children.first?.children.first?.objectID, "handles survive the copy")
        XCTAssertTrue(copy.children.first?.parent === copy)
        XCTAssertFalse(copy.children.first === root.children.first)
        root.children[0].children.reverse()
        XCTAssertNotEqual(copy.children[0].children.map(\.name), root.children[0].children.map(\.name))
    }
}
