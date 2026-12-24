import XCTest
@testable import MacDiskMapKit

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class ScannerTests: XCTestCase {
    var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("macdiskmap-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Restore permissions so cleanup works.
        if let e = FileManager.default.enumerator(at: temp, includingPropertiesForKeys: nil) {
            for case let url as URL in e {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
        try? FileManager.default.removeItem(at: temp)
    }

    @discardableResult
    func write(_ relative: String, bytes: Int) throws -> URL {
        let url = temp.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    func testLogicalSizesAndCounts() async throws {
        try write("a.txt", bytes: 1000)
        try write("sub/b.txt", bytes: 2000)
        try write("sub/deep/c.txt", bytes: 3000)
        try FileManager.default.createDirectory(at: temp.appendingPathComponent("empty"), withIntermediateDirectories: true)

        let result = try await DiskScanner().scan(root: temp)
        let root = result.root
        XCTAssertEqual(root.logicalSize, 6000)
        XCTAssertEqual(root.fileCount, 3)
        XCTAssertEqual(root.folderCount, 3) // sub, deep, empty
        XCTAssertEqual(root.children.count, 3)

        let sub = try XCTUnwrap(root.children.first { $0.name == "sub" })
        XCTAssertEqual(sub.logicalSize, 5000)
        XCTAssertEqual(sub.folderCount, 1)
        XCTAssertEqual(sub.fileCount, 2)
        let deep = try XCTUnwrap(sub.children.first { $0.name == "deep" })
        XCTAssertEqual(deep.logicalSize, 3000)
        XCTAssertEqual(deep.parent === sub, true)
        XCTAssertEqual(deep.pathFromRoot.map(\.name), [root.name, "sub", "deep"])

        XCTAssertGreaterThanOrEqual(root.allocatedSize, 6000 - 0) // allocated is block-rounded
        XCTAssertEqual(result.progress.filesScanned, 3)
        XCTAssertEqual(result.progress.directoriesScanned, 4)
    }

    func testHardLinksCountedOnce() async throws {
        let a = try write("a.bin", bytes: 100_000)
        let b = temp.appendingPathComponent("other/b.bin")
        try FileManager.default.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(link(a.path, b.path), 0)

        let result = try await DiskScanner().scan(root: temp)
        try write("single.bin", bytes: 100_000)
        let result2 = try await DiskScanner().scan(root: temp)

        let nodes = result.root.children.flatMap { [$0] + $0.children }
        let duplicates = nodes.filter(\.isDuplicateHardLink)
        XCTAssertEqual(duplicates.count, 1)

        // Both totals for the linked file pair equal one copy (plus directory metadata):
        // a hard-linked inode is counted once per scan, in File Size and in Size on Disk.
        let linkedAllocated = result.root.allocatedSize
        XCTAssertEqual(result.root.logicalSize, 100_000)
        XCTAssertEqual(result2.root.logicalSize, 200_000)
        XCTAssertLessThan(linkedAllocated, 200_000)
        XCTAssertGreaterThanOrEqual(linkedAllocated, 100_000)
    }

    func testSymbolicLinksAreNotFollowed() async throws {
        try write("real/file.txt", bytes: 5000)
        let linkURL = temp.appendingPathComponent("link-to-real")
        XCTAssertEqual(symlink(temp.appendingPathComponent("real").path, linkURL.path), 0)
        // A symlink loop must not hang the scan.
        XCTAssertEqual(symlink(temp.path, temp.appendingPathComponent("real/loop").path), 0)

        let result = try await DiskScanner().scan(root: temp)
        let linkNode = try XCTUnwrap(result.root.children.first { $0.name == "link-to-real" })
        XCTAssertEqual(linkNode.kind, .symbolicLink)
        XCTAssertTrue(linkNode.children.isEmpty)
        XCTAssertEqual(result.root.fileCount, 1)
    }

    func testUnreadableDirectoryIsRecorded() async throws {
        try write("ok.txt", bytes: 10)
        let locked = temp.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: locked.appendingPathComponent("hidden.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        if getuid() == 0 {
            throw XCTSkip("root can read everything")
        }

        let result = try await DiskScanner().scan(root: temp)
        let node = try XCTUnwrap(result.root.children.first { $0.name == "locked" })
        XCTAssertFalse(node.isReadable)
        XCTAssertEqual(result.progress.unreadableItems, 1)
        XCTAssertEqual(result.permissionDeniedCount, 1)
        XCTAssertEqual(result.unreadablePaths, [locked.path])
    }

    func testRootErrors() async throws {
        do {
            _ = try await DiskScanner().scan(root: temp.appendingPathComponent("missing"))
            XCTFail("expected error")
        } catch let error as DiskScanner.ScanError {
            guard case .rootNotFound = error else { return XCTFail("wrong error \(error)") }
        }
        let file = try write("f.txt", bytes: 1)
        do {
            _ = try await DiskScanner().scan(root: file)
            XCTFail("expected error")
        } catch let error as DiskScanner.ScanError {
            XCTAssertEqual(error, .rootNotDirectory(file.standardizedFileURL.path))
        }
    }

    func testCancellation() async throws {
        for i in 0..<400 {
            try write("d\(i % 20)/e\(i % 5)/f\(i).bin", bytes: 100)
        }
        let root = temp!
        let task = Task {
            try await DiskScanner().scan(root: root)
        }
        task.cancel()
        do {
            _ = try await task.value
            // A tiny tree can finish before cancellation is observed; acceptable.
        } catch is CancellationError {
        }
    }

    func testCancellationWhileWorkersWait() async throws {
        // Cancelling from outside must not hang, even with several workers.
        let root = temp!
        for i in 0..<50 { try write("d\(i)/f.bin", bytes: 10) }
        for _ in 0..<20 {
            var options = ScanOptions()
            options.maxConcurrentDirectories = 4
            let task = Task { try await DiskScanner().scan(root: root, options: options) }
            task.cancel()
            let finished = expectation(description: "scan returned")
            Task {
                _ = try? await task.value
                finished.fulfill()
            }
            await fulfillment(of: [finished], timeout: 10)
        }
    }

    /// Collects progress callbacks from the scanner's worker threads.
    final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var reports: [ScanProgress] = []
        private var finished = false

        func record(_ progress: ScanProgress) {
            lock.lock(); defer { lock.unlock() }
            reports.append(progress)
        }

        func markFinished() {
            lock.lock(); defer { lock.unlock() }
            finished = true
        }

        /// Reports that arrived while the scan was still running and already counted items.
        var liveReportsWithItems: [ScanProgress] {
            lock.lock(); defer { lock.unlock() }
            return reports.filter { $0.filesScanned > 0 || $0.directoriesScanned > 1 }
        }

        var count: Int {
            lock.lock(); defer { lock.unlock() }
            return reports.count
        }

        var allReports: [ScanProgress] {
            lock.lock(); defer { lock.unlock() }
            return reports
        }

        var isFinished: Bool {
            lock.lock(); defer { lock.unlock() }
            return finished
        }
    }

    func testProgressReportsItemsWhileScanning() async throws {
        for i in 0..<3000 {
            try write("d\(i % 30)/e\(i % 6)/f\(i).bin", bytes: 1000)
        }
        let log = ProgressLog()
        let result = try await DiskScanner().scan(root: temp) { progress in
            log.record(progress)
        }
        log.markFinished()
        XCTAssertEqual(result.root.fileCount, 3000)
        XCTAssertGreaterThan(log.count, 0, "progress should be reported during the scan")
        XCTAssertFalse(log.liveReportsWithItems.isEmpty, "progress should include counted items before the scan ends")
    }

    func testProgressIsReportedWhileListingOneLargeDirectory() async throws {
        // One flat folder with thousands of files and no subfolders. Progress used to be
        // reported only after the whole folder was listed, so the counters froze meanwhile.
        let fileCount = 5000
        for i in 0..<fileCount {
            try write("flat/f\(i).bin", bytes: 1000)
        }
        let root = temp.appendingPathComponent("flat", isDirectory: true)
        let log = ProgressLog()
        let result = try await DiskScanner().scan(root: root) { progress in
            log.record(progress)
        }
        XCTAssertEqual(result.root.fileCount, fileCount)
        XCTAssertEqual(result.progress.filesScanned, fileCount)
        XCTAssertEqual(result.progress.directoriesScanned, 1)

        // Reports that counted files while the folder itself had not finished yet.
        let midDirectory = log.allReports.filter { $0.filesScanned > 0 && $0.directoriesScanned == 0 }
        XCTAssertFalse(midDirectory.isEmpty, "progress should be reported before the large folder finishes")
        XCTAssertTrue(midDirectory.contains { $0.allocatedBytes > 0 }, "mid-folder progress should include bytes")
        XCTAssertTrue(midDirectory.contains { $0.filesScanned < fileCount }, "mid-folder progress should be partial")
        XCTAssertTrue(midDirectory.allSatisfy { $0.currentPath == root.path }, "the folder being listed should be shown")
    }

    func testProgressIsDeliveredToTheCallerWhileTheCooperativePoolIsBusy() async throws {
        // Progress used to be handed to the UI through Swift concurrency tasks. Those tasks share
        // the cooperative thread pool with everything else, so keep every cooperative thread busy
        // here and check that the scan still reports progress and finishes promptly.
        for i in 0..<3000 {
            try write("d\(i % 30)/e\(i % 6)/f\(i).bin", bytes: 1000)
        }
        let cores = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let release = DispatchSemaphore(value: 0)
        let busy = DispatchGroup()
        for _ in 0..<(cores * 2) {
            busy.enter()
            Thread.detachNewThread {
                release.wait()
                busy.leave()
            }
        }
        defer {
            for _ in 0..<(cores * 2) { release.signal() }
        }

        let log = ProgressLog()
        let root = temp!
        let started = Date()
        let result = try await DiskScanner().scan(root: root) { progress in
            log.record(progress)
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(result.root.fileCount, 3000)
        XCTAssertGreaterThan(log.count, 0)
        XCTAssertLessThan(elapsed, 20, "scan took \(elapsed)s")
    }

    func testCancellationDuringScanReturnsPromptly() async throws {
        for i in 0..<20000 {
            try write("d\(i % 100)/e\(i % 10)/f\(i).bin", bytes: 10)
        }
        let root = temp!
        let started = expectation(description: "scan reported progress")
        started.assertForOverFulfill = false
        let task = Task {
            try await DiskScanner().scan(root: root) { _ in started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 10)
        let cancelledAt = Date()
        task.cancel()
        do {
            _ = try await task.value
            // The scan may finish just before the cancellation arrives.
        } catch is CancellationError {
        }
        let delay = Date().timeIntervalSince(cancelledAt)
        XCTAssertLessThan(delay, 5, "cancelling took \(delay)s")
    }

    func testParallelAndSerialGiveSameTotals() async throws {
        for i in 0..<300 {
            try write("d\(i % 15)/e\(i % 4)/f\(i).bin", bytes: 1000 + i)
        }
        var serial = ScanOptions(); serial.maxConcurrentDirectories = 1
        var parallel = ScanOptions(); parallel.maxConcurrentDirectories = 8
        let a = try await DiskScanner().scan(root: temp, options: serial)
        let b = try await DiskScanner().scan(root: temp, options: parallel)
        XCTAssertEqual(a.root.logicalSize, b.root.logicalSize)
        XCTAssertEqual(a.root.allocatedSize, b.root.allocatedSize)
        XCTAssertEqual(a.root.fileCount, 300)
        XCTAssertEqual(b.root.fileCount, 300)
        XCTAssertEqual(b.progress.directoriesScanned, 1 + 15 + 15 * 4)
    }

    func testSorting() async throws {
        try write("small.txt", bytes: 10)
        try write("Big.txt", bytes: 5000)
        try write("medium/x.txt", bytes: 1000)
        let root = try await DiskScanner().scan(root: temp).root

        root.sortRecursively(FileNodeSort(field: .size, ascending: false), mode: .logical)
        XCTAssertEqual(root.children.map(\.name), ["Big.txt", "medium", "small.txt"])

        root.sortRecursively(FileNodeSort(field: .size, ascending: true), mode: .logical)
        XCTAssertEqual(root.children.map(\.name), ["small.txt", "medium", "Big.txt"])

        root.sortRecursively(FileNodeSort(field: .name, ascending: true), mode: .logical)
        XCTAssertEqual(root.children.map(\.name), ["Big.txt", "medium", "small.txt"])
        try write("medium/y.txt", bytes: 20)
        let counted = try await DiskScanner().scan(root: temp).root
        counted.sortRecursively(FileNodeSort(field: .itemCount, ascending: false), mode: .logical)
        XCTAssertEqual(counted.children.first?.name, "medium")

        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        try FileManager.default.setAttributes([.modificationDate: late], ofItemAtPath: temp.appendingPathComponent("small.txt").path)
        try FileManager.default.setAttributes([.modificationDate: early], ofItemAtPath: temp.appendingPathComponent("Big.txt").path)
        let dated = try await DiskScanner().scan(root: temp).root
        dated.sortRecursively(FileNodeSort(field: .modificationDate, ascending: false), mode: .logical)
        XCTAssertLessThan(dated.children.firstIndex(where: { $0.name == "small.txt" })!,
                          dated.children.firstIndex(where: { $0.name == "Big.txt" })!)
        dated.sortRecursively(FileNodeSort(field: .modificationDate, ascending: true), mode: .logical)
        XCTAssertLessThan(dated.children.firstIndex(where: { $0.name == "Big.txt" })!,
                          dated.children.firstIndex(where: { $0.name == "small.txt" })!)

    }

    func testFirmlinkTwinsParsingAndExclusion() {
        let contents = "Users\tUsers\n/Applications\tApplications\n# comment\n/Library\tLibrary\n"
        let twins = Firmlinks.twinPaths(fromFirmlinksFile: contents)
        XCTAssertEqual(twins, ["/System/Volumes/Data/Users", "/System/Volumes/Data/Applications", "/System/Volumes/Data/Library"])

        XCTAssertEqual(Firmlinks.exclusions(forRoot: "/", twins: twins), twins)
        // Scanning the Data volume itself: its folders are the real ones, nothing to skip.
        XCTAssertTrue(Firmlinks.exclusions(forRoot: "/System/Volumes/Data", twins: twins).isEmpty)
        XCTAssertTrue(Firmlinks.exclusions(forRoot: "/Users/me", twins: twins).isEmpty)
        XCTAssertFalse(Firmlinks.isInside("/Users2", root: "/Users"))
    }

    func testNodeLookup() async throws {
        try write("sub/deep/c.txt", bytes: 3)
        let root = try await DiskScanner().scan(root: temp).root
        let target = temp.appendingPathComponent("sub/deep/c.txt").path
        XCTAssertEqual(root.node(withID: target)?.name, "c.txt")
        XCTAssertNil(root.node(withID: temp.path + "/nope"))
    }

    func testPOSIXErrorDescriptionIsThreadSafe() {
        let codes: [Int32] = [ENOENT, EACCES, EPERM, EIO, ENOTDIR]
        let expected = Dictionary(uniqueKeysWithValues: codes.map { ($0, POSIX.errorDescription($0)) })
        for (code, text) in expected {
            XCTAssertFalse(text.isEmpty, "Expected non-empty description for errno \(code)")
        }
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "posix.strerror.test", attributes: .concurrent)
        let lock = NSLock()
        var mismatches = 0
        for _ in 0..<8 {
            group.enter()
            queue.async {
                defer { group.leave() }
                for i in 0..<200 {
                    let code = codes[i % codes.count]
                    let got = POSIX.errorDescription(code)
                    if got != expected[code] {
                        lock.lock()
                        mismatches += 1
                        lock.unlock()
                    }
                }
            }
        }
        group.wait()
        XCTAssertEqual(mismatches, 0)
    }
}
