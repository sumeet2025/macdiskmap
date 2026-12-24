import XCTest
@testable import MacDiskMapKit

final class DuplicateFinderTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("dups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    private func write(_ relative: String, _ data: Data, modified: Date? = nil) throws -> URL {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    private func scan() async throws -> FileNode {
        try await DiskScanner().scan(root: base).root
    }

    private func bytes(_ count: Int, seed: UInt8) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
    }

    // MARK: SHA-256

    func testContentHasherVectors() {
        XCTAssertEqual(ContentHasher.hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(ContentHasher.hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(ContentHasher.hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testStreamingMatchesOneShot() {
        let data = bytes(200_003, seed: 7)
        var streamed = ContentHasher()
        var offset = 0
        for size in [1, 63, 64, 65, 1000, 4096] where offset < data.count {
            streamed.update(data.subdata(in: offset..<min(data.count, offset + size)))
            offset += size
        }
        streamed.update(data.subdata(in: offset..<data.count))
        XCTAssertEqual(streamed.finalizeHex(), ContentHasher.hex(data))
    }

    // MARK: Finding

    func testFindsIdenticalFilesAndSortsByWaste() async throws {
        let big = bytes(300_000, seed: 1)
        try write("a/big.bin", big)
        try write("b/big copy.bin", big)
        try write("c/big again.bin", big)
        let small = Data("hello".utf8)
        try write("a/hello.txt", small)
        try write("b/hello.txt", small)
        try write("a/unique.txt", Data("unique".utf8))

        let report = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: try await scan())
        XCTAssertEqual(report.groups.count, 2)
        XCTAssertEqual(report.groups[0].files.count, 3)
        XCTAssertEqual(report.groups[0].wastedBytes, 600_000)
        XCTAssertEqual(report.groups[1].files.map(\.name), ["hello.txt", "hello.txt"])
        XCTAssertEqual(report.wastedBytes, 600_005)
        XCTAssertEqual(report.duplicateFileCount, 5)
        XCTAssertEqual(report.groups[0].id, ContentHasher.hex(big))
    }

    func testSameSizeAndEdgesButDifferentMiddleIsNotADuplicate() async throws {
        let one = bytes(400_000, seed: 3)
        var two = one
        two[200_000] ^= 0xFF // differs only in the middle
        try write("one.bin", one)
        try write("two.bin", two)
        let report = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: try await scan())
        XCTAssertTrue(report.groups.isEmpty)
        XCTAssertEqual(report.filesChecked, 2)
    }

    func testFilesBetweenOneAndTwoEdgesCompareFully() async throws {
        let edge = 1024
        let a = bytes(1500, seed: 9)
        var b = a
        b[1100] ^= 0x01 // past the head, inside the tail read
        try write("a.bin", a)
        try write("b.bin", b)
        try write("c.bin", a)
        let report = DuplicateFinder(minimumSize: 1, edgeBytes: edge, exclusions: .none).find(in: try await scan())
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(report.groups[0].files.map(\.name), ["a.bin", "c.bin"])
    }

    func testSkipsEmptyFilesSymlinksAndHardLinks() async throws {
        try write("empty1", Data())
        try write("empty2", Data())
        let original = try write("photo.jpg", bytes(5000, seed: 2))
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("link.jpg"), withDestinationURL: original)
        try FileManager.default.linkItem(at: original, to: base.appendingPathComponent("hardlink.jpg"))
        let report = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: try await scan())
        XCTAssertTrue(report.groups.isEmpty, "\(report.groups)")
    }

    func testPhotosAndVideosFilter() async throws {
        let pic = bytes(3000, seed: 4)
        try write("x/IMG_1.HEIC", pic)
        try write("y/IMG_1.HEIC", pic)
        let doc = bytes(3000, seed: 5)
        try write("x/notes.txt", doc)
        try write("y/notes.txt", doc)
        let root = try await scan()
        XCTAssertEqual(DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: root).groups.count, 2)
        let media = DuplicateFinder(filter: .photosAndVideos, minimumSize: 1, exclusions: .none).find(in: root)
        XCTAssertEqual(media.groups.count, 1)
        XCTAssertTrue(media.groups[0].isPhotoOrVideo)
    }

    func testMinimumSize() async throws {
        try write("a", Data("same".utf8))
        try write("b", Data("same".utf8))
        let root = try await scan()
        XCTAssertEqual(DuplicateFinder(minimumSize: 5, exclusions: .none).find(in: root).groups.count, 0)
        XCTAssertEqual(DuplicateFinder(minimumSize: 4, exclusions: .none).find(in: root).groups.count, 1)
    }

    func testCancelStopsEarly() async throws {
        let data = bytes(10_000, seed: 6)
        for i in 0..<10 { try write("f\(i).bin", data) }
        let root = try await scan()
        var calls = 0
        let report = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: root, isCancelled: { calls += 1; return calls > 5 })
        XCTAssertTrue(report.cancelled)
        XCTAssertTrue(report.groups.isEmpty)
    }

    func testProgressReachesTheEnd() async throws {
        let data = bytes(300_000, seed: 8)
        try write("a.bin", data)
        try write("b.bin", data)
        var last: DuplicateProgress?
        _ = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: try await scan(), progress: { last = $0 })
        XCTAssertEqual(last?.phase, .fullHash)
        XCTAssertEqual(last?.fraction, 1)
    }

    // MARK: Auto-select

    private func group() -> DuplicateGroup {
        let now = Date(timeIntervalSince1970: 1_000_000)
        return DuplicateGroup(id: "h", size: 100, files: [
            DuplicateFile(path: "/Users/sam/Pictures/2019/trip/IMG_1.jpg", size: 100, modificationDate: now.addingTimeInterval(-300)),
            DuplicateFile(path: "/Users/sam/Desktop/IMG_1.jpg", size: 100, modificationDate: now),
            DuplicateFile(path: "/Users/sam/Downloads/x/IMG_1 copy.jpg", size: 100, modificationDate: now.addingTimeInterval(-100)),
        ])
    }

    func testKeepers() {
        XCTAssertEqual(DuplicateFinder.keeper(in: group(), rule: .oldest)?.path, "/Users/sam/Pictures/2019/trip/IMG_1.jpg")
        XCTAssertEqual(DuplicateFinder.keeper(in: group(), rule: .newest)?.path, "/Users/sam/Desktop/IMG_1.jpg")
        XCTAssertEqual(DuplicateFinder.keeper(in: group(), rule: .shortestPath)?.path, "/Users/sam/Desktop/IMG_1.jpg")
    }

    func testAutoSelectLeavesOneAndSkipsProtected() {
        let groups = [group()]
        let selected = DuplicateFinder.autoSelect(groups, rule: .newest)
        XCTAssertEqual(selected, ["/Users/sam/Pictures/2019/trip/IMG_1.jpg", "/Users/sam/Downloads/x/IMG_1 copy.jpg"])
        XCTAssertEqual(DuplicateFinder.bytes(of: selected, in: groups), 200)

        let guarded = DuplicateFinder.autoSelect(groups, rule: .newest, isProtected: { $0.contains("/Pictures/") })
        XCTAssertEqual(guarded, ["/Users/sam/Downloads/x/IMG_1 copy.jpg"])
    }

    func testBytesNeverCountsTheLastCopy() {
        let groups = [group()]
        let all = Set(groups[0].files.map(\.path))
        XCTAssertEqual(DuplicateFinder.bytes(of: all, in: groups), 200)
    }

    func testSkipsDatalessZeroBlockFiles() async throws {
        // Create two identical sparse (zero-block) files to simulate dataless cloud placeholders.
        for name in ["cloud1.bin", "cloud2.bin"] {
            let url = base.appendingPathComponent(name)
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 1024 * 1024)
            try handle.close()
        }
        let root = try await scan()
        let report = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: root)
        XCTAssertTrue(report.groups.isEmpty)
        XCTAssertEqual(report.skippedDataless, 2)
    }

    func testSmallFileGroupSurvivesDisappearedFirstFile() async throws {
        let data = Data("small duplicate content".utf8)
        let a = try write("a.txt", data)
        try write("b.txt", data)
        try write("c.txt", data)
        let root = try await scan()
        // Delete the first copy after scanning so it's missing when DuplicateFinder reads files.
        try FileManager.default.removeItem(at: a)

        let report = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: root)
        XCTAssertEqual(report.unreadable, [a.standardizedFileURL.path])
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(report.groups[0].id, ContentHasher.hex(data))
        XCTAssertEqual(report.groups[0].files.map(\.name), ["b.txt", "c.txt"])
    }
}
