import XCTest
@testable import MacDiskMapKit

final class ComparerTests: XCTestCase {
    var base: URL!
    var left: URL!
    var right: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("macdiskmap-compare-\(UUID().uuidString)")
        left = base.appendingPathComponent("left")
        right = base.appendingPathComponent("right")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    func write(_ root: URL, _ relative: String, _ contents: String, modified: Date? = nil) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    func flatten(_ node: CompareNode) -> [String: CompareStatus] {
        var out: [String: CompareStatus] = [:]
        for child in node.children {
            out[child.id] = child.status
            for (k, v) in flatten(child) { out[k] = v }
        }
        return out
    }

    func testClassifiesAllStatuses() async throws {
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let new = Date(timeIntervalSince1970: 1_700_000_000)

        try write(left, "same.txt", "hello", modified: old)
        try write(right, "same.txt", "hello", modified: old)

        try write(left, "only-left.txt", "x")
        try write(right, "only-right.txt", "y")

        try write(left, "size.txt", "short")
        try write(right, "size.txt", "much longer content")

        try write(left, "date.txt", "same-size", modified: old)
        try write(right, "date.txt", "same-size", modified: new)

        try write(left, "sub/a.txt", "a", modified: old)
        try write(right, "sub/a.txt", "a", modified: old)
        try write(left, "diffdir/b.txt", "b")
        try write(right, "diffdir/c.txt", "c")

        // Type mismatch: folder on left, file on right.
        try write(left, "thing/inside.txt", "z")
        try write(right, "thing", "file")

        let result = try await FolderComparer().compare(left: left, right: right)
        let statuses = flatten(result.root)

        XCTAssertEqual(statuses["same.txt"], .identical)
        XCTAssertEqual(statuses["only-left.txt"], .onlyInLeft)
        XCTAssertEqual(statuses["only-right.txt"], .onlyInRight)
        XCTAssertEqual(statuses["size.txt"], .differentSize)
        XCTAssertEqual(statuses["date.txt"], .differentDate)
        XCTAssertEqual(statuses["sub"], .folderIdentical)
        XCTAssertEqual(statuses["sub/a.txt"], .identical)
        XCTAssertEqual(statuses["diffdir"], .folderWithDifferences)
        XCTAssertEqual(statuses["diffdir/b.txt"], .onlyInLeft)
        XCTAssertEqual(statuses["diffdir/c.txt"], .onlyInRight)
        XCTAssertEqual(statuses["thing"], .typeMismatch)
        XCTAssertEqual(result.root.status, .folderWithDifferences)

        XCTAssertEqual(result.summary[.onlyInLeft], 2)
        XCTAssertEqual(result.summary[.onlyInRight], 2)
        XCTAssertGreaterThan(result.summary.differenceCount, 0)
    }

    func testIdenticalTrees() async throws {
        let d = Date(timeIntervalSince1970: 1_650_000_000)
        try write(left, "a/b/c.txt", "content", modified: d)
        try write(right, "a/b/c.txt", "content", modified: d)
        let result = try await FolderComparer().compare(left: left, right: right)
        XCTAssertEqual(result.root.status, .folderIdentical)
        XCTAssertEqual(result.summary.differenceCount, 0)
    }

    func testContentCheckDetectsSameSizeDifferentContent() async throws {
        let d = Date(timeIntervalSince1970: 1_650_000_000)
        try write(left, "f.bin", "aaaa", modified: d)
        try write(right, "f.bin", "bbbb", modified: d)

        let without = try await FolderComparer().compare(left: left, right: right)
        XCTAssertEqual(flatten(without.root)["f.bin"], .identical)

        var options = CompareOptions()
        options.compareContents = true
        let with = try await FolderComparer().compare(left: left, right: right, options: options)
        XCTAssertEqual(flatten(with.root)["f.bin"], .differentContent)
    }

    func testContentCheckSameContentDifferentDateIsIdentical() async throws {
        try write(left, "f.bin", "same", modified: Date(timeIntervalSince1970: 1_600_000_000))
        try write(right, "f.bin", "same", modified: Date(timeIntervalSince1970: 1_700_000_000))
        var options = CompareOptions()
        options.compareContents = true
        let result = try await FolderComparer().compare(left: left, right: right, options: options)
        XCTAssertEqual(flatten(result.root)["f.bin"], .identical)
    }

    func testDatesIgnoredWhenDisabled() async throws {
        try write(left, "f.bin", "same", modified: Date(timeIntervalSince1970: 1_600_000_000))
        try write(right, "f.bin", "same", modified: Date(timeIntervalSince1970: 1_700_000_000))
        var options = CompareOptions()
        options.compareDates = false
        let result = try await FolderComparer().compare(left: left, right: right, options: options)
        XCTAssertEqual(flatten(result.root)["f.bin"], .identical)
    }

    func testOnlyOneSideFolderListsItsContents() async throws {
        try write(left, "folder/x.txt", "x")
        try write(left, "folder/deep/y.txt", "y")
        let result = try await FolderComparer().compare(left: left, right: right)
        let statuses = flatten(result.root)
        XCTAssertEqual(statuses["folder"], .onlyInLeft)
        XCTAssertEqual(statuses["folder/x.txt"], .onlyInLeft)
        XCTAssertEqual(statuses["folder/deep/y.txt"], .onlyInLeft)
    }

    func testRootErrors() async throws {
        let file = left.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        do {
            _ = try await FolderComparer().compare(left: file, right: right)
            XCTFail("expected error")
        } catch let error as FolderComparer.CompareError {
            guard case .notDirectory = error else { return XCTFail("wrong error") }
        }
    }

    func testSHA256KnownAnswers() throws {
        let dir = base!
        let empty = dir.appendingPathComponent("empty")
        try Data().write(to: empty)
        XCTAssertEqual(try SHA256Hasher.hexDigestOfFile(at: empty.path),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let abc = dir.appendingPathComponent("abc")
        try Data("abc".utf8).write(to: abc)
        XCTAssertEqual(try SHA256Hasher.hexDigestOfFile(at: abc.path),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // Multi-block (> 64 bytes) and multi-chunk content.
        let big = dir.appendingPathComponent("big")
        try Data(repeating: 0x61, count: 1_000_000).write(to: big)
        XCTAssertEqual(try SHA256Hasher.hexDigestOfFile(at: big.path),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testNormalizesUnicodeNFCAndNFDFilenames() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmp-unicode-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let left = dir.appendingPathComponent("left")
        let right = dir.appendingPathComponent("right")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)

        let nfdName = "cafe\u{0301}.txt" // decomposed (macOS HFS+/APFS style)
        let nfcName = "caf\u{00E9}.txt"  // precomposed (Android/Linux style)
        let payload = Data("espresso".utf8)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let leftFile = left.appendingPathComponent(nfdName)
        let rightFile = right.appendingPathComponent(nfcName)
        try payload.write(to: leftFile)
        try payload.write(to: rightFile)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: leftFile.path)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: rightFile.path)

        // Direct directory comparison
        let dirResult = try await FolderComparer().compare(left: left, right: right)
        XCTAssertEqual(dirResult.root.children.count, 1)
        XCTAssertEqual(dirResult.root.children.first?.status, .identical)
        XCTAssertEqual(dirResult.summary[.onlyInLeft], 0)
        XCTAssertEqual(dirResult.summary[.onlyInRight], 0)

        // Tree comparison
        let leftTree = try await DiskScanner().scan(root: left).root
        let rightTree = try await DiskScanner().scan(root: right).root
        let treeResult = try await FolderComparer().compare(leftTree: leftTree, rightTree: rightTree)
        XCTAssertEqual(treeResult.root.children.count, 1)
        XCTAssertEqual(treeResult.root.children.first?.status, .identical)
    }

    func testCancellingTaskStopsComparison() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmp-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let left = dir.appendingPathComponent("left")
        let right = dir.appendingPathComponent("right")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)

        // Create enough files so cancellation hits mid-walk.
        let payload = Data(repeating: 0xAB, count: 65_536)
        for i in 0..<200 {
            try payload.write(to: left.appendingPathComponent("file_\(i).bin"))
            try payload.write(to: right.appendingPathComponent("file_\(i).bin"))
        }

        let task = Task {
            try await FolderComparer().compare(
                left: left,
                right: right,
                options: CompareOptions(mode: .contents)
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }
}
