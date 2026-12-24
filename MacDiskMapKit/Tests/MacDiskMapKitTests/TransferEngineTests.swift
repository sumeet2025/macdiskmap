import XCTest
@testable import MacDiskMapKit

/// Shared helpers: temp folders, writing files with fixed dates, finding nodes.
class TransferTestCase: XCTestCase {
    var dir: URL!
    var left: URL!
    var right: URL!
    var trashed: [URL] = []
    let fixedDate = Date(timeIntervalSince1970: 1_600_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("macdiskmap-transfer-\(UUID().uuidString)")
        left = dir.appendingPathComponent("left")
        right = dir.appendingPathComponent("right")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        trashed = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func write(_ base: URL, _ path: String, _ content: String, date: Date? = nil) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date ?? fixedDate], ofItemAtPath: url.path)
    }

    func read(_ base: URL, _ path: String) -> String? {
        (try? Data(contentsOf: base.appendingPathComponent(path))).flatMap { String(data: $0, encoding: .utf8) }
    }

    func exists(_ base: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: base.appendingPathComponent(path).path)
    }

    func trash(_ url: URL) throws {
        trashed.append(url)
        try FileManager.default.removeItem(at: url)
    }

    func node(_ root: CompareNode, _ id: String) -> CompareNode {
        func find(_ n: CompareNode) -> CompareNode? {
            if n.id == id { return n }
            for c in n.children { if let f = find(c) { return f } }
            return nil
        }
        return find(root) ?? { XCTFail("no node \(id)"); return root }()
    }

    func compare() async throws -> CompareResult {
        try await FolderComparer().compare(left: left, right: right)
    }

    func macEndpoints() -> (LocalTransferEndpoint, LocalTransferEndpoint) {
        (LocalTransferEndpoint(root: left, trash: { [unowned self] in try self.trash($0) }),
         LocalTransferEndpoint(root: right, trash: { [unowned self] in try self.trash($0) }))
    }
}

final class TransferPlannerTests: TransferTestCase {
    func testPlanForFolderListsOnlyWhatIsMissingOrDifferent() async throws {
        try write(left, "photos/a.jpg", "AAAA")
        try write(left, "photos/b.jpg", "same")
        try write(right, "photos/b.jpg", "same")
        try write(left, "photos/c.jpg", "new-version")
        try write(right, "photos/c.jpg", "old")
        try write(left, "photos/sub/d.jpg", "DD")
        let result = try await compare()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "photos")], direction: .leftToRight, kind: .copy)

        XCTAssertEqual(plan.items.map(\.id), ["photos/a.jpg", "photos/c.jpg", "photos/sub", "photos/sub/d.jpg"])
        XCTAssertEqual(plan.items.map(\.action), [.copyFile, .copyFile, .createFolder, .copyFile])
        XCTAssertEqual(plan.conflicts.map(\.id), ["photos/c.jpg"])
        XCTAssertEqual(plan.identicalCount, 1)
        XCTAssertEqual(plan.fileCount, 3)
        XCTAssertEqual(plan.folderCount, 1)
        XCTAssertEqual(plan.totalBytes, 4 + 11 + 2)
        XCTAssertNotNil(plan.targetFolders["photos"])
    }

    func testSelectingAFolderAndItsChildCountsTheChildOnce() async throws {
        try write(left, "a/x.txt", "x")
        try write(left, "a/y.txt", "y")
        let result = try await compare()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "a/x.txt"), node(result.root, "a"), node(result.root, "a/y.txt")],
                                        direction: .leftToRight, kind: .copy)
        XCTAssertEqual(plan.items.map(\.id), ["a", "a/x.txt", "a/y.txt"])
    }

    func testDirectionRightToLeftUsesTheRightSideAsSource() async throws {
        try write(right, "only-right.txt", "R")
        try write(left, "only-left.txt", "L")
        let result = try await compare()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "only-right.txt"), node(result.root, "only-left.txt")],
                                        direction: .rightToLeft, kind: .copy)
        XCTAssertEqual(plan.items.map(\.id), ["only-right.txt"], "a row with nothing on the source side sends nothing")
    }

    func testTypeMismatchAndSymlinksAreBlockedNotOverwritten() async throws {
        try write(left, "thing", "a file")
        try write(right, "thing/inside.txt", "a folder on the right")
        try write(left, "real.txt", "r")
        try FileManager.default.createSymbolicLink(at: left.appendingPathComponent("link"), withDestinationURL: left.appendingPathComponent("real.txt"))
        let result = try await compare()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "thing"), node(result.root, "link")], direction: .leftToRight, kind: .move)
        XCTAssertTrue(plan.items.isEmpty)
        XCTAssertEqual(Set(plan.blocked.map(\.relativePath)), ["thing", "link"])
    }

    func testMovePlanIncludesIdenticalFilesAsRemoveOnly() async throws {
        try write(left, "f/same.txt", "same")
        try write(right, "f/same.txt", "same")
        let result = try await compare()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "f")], direction: .leftToRight, kind: .move)
        XCTAssertEqual(plan.items.map(\.action), [.removeSourceOnly])
        XCTAssertEqual(plan.sourceFolders.map(\.relativePath), ["f"])
    }

    func testSelectingAFileInsideAFolderTheTargetLacksCreatesTheFoldersFirst() async throws {
        try write(left, "b/deep/x.txt", "x")
        try write(left, "b/deep/y.txt", "y")
        let result = try await compare()
        let plan = TransferPlanner.plan(nodes: [node(result.root, "b/deep/x.txt"), node(result.root, "b/deep/y.txt")],
                                        direction: .leftToRight, kind: .copy)
        XCTAssertEqual(plan.items.map(\.id), ["b", "b/deep", "b/deep/x.txt", "b/deep/y.txt"])
        XCTAssertEqual(plan.items.map(\.action), [.createFolder, .createFolder, .copyFile, .copyFile])
    }

    func testKeepBothNaming() {
        XCTAssertEqual(KeepBothNaming.name("photo.jpg", attempt: 1), "photo copy.jpg")
        XCTAssertEqual(KeepBothNaming.name("photo.jpg", attempt: 3), "photo copy 3.jpg")
        XCTAssertEqual(KeepBothNaming.name("README", attempt: 2), "README copy 2")
        XCTAssertEqual(KeepBothNaming.firstFree(for: "a.txt") { $0 == "a copy.txt" }, "a copy 2.txt")
    }
}

final class MacTransferTests: TransferTestCase {
    private func run(_ ids: [String], _ result: CompareResult, direction: TransferDirection = .leftToRight, kind: TransferKind,
                     resolutions: [String: ConflictResolution] = [:], renaming: Bool = true,
                     isCancelled: @escaping () -> Bool = { false }) -> (TransferPlan, TransferReport) {
        let plan = TransferPlanner.plan(nodes: ids.map { node(result.root, $0) }, direction: direction, kind: kind)
        let (l, r) = macEndpoints()
        var engine = direction == .leftToRight ? TransferEngine(kind: kind, source: l, target: r) : TransferEngine(kind: kind, source: r, target: l)
        engine.renameWithinVolume = renaming
        return (plan, engine.run(plan: plan, resolutions: resolutions, isCancelled: isCancelled))
    }

    func testCopyFileToTheOtherSideKeepsTheSource() async throws {
        try write(left, "docs/a.txt", "hello")
        let (_, report) = run(["docs/a.txt"], try await compare(), kind: .copy)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "docs/a.txt"), "hello")
        XCTAssertEqual(read(left, "docs/a.txt"), "hello")
        XCTAssertEqual(report.filesCopied, 1)
        XCTAssertEqual(report.bytesCopied, 5)
        XCTAssertTrue(trashed.isEmpty)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: right.appendingPathComponent("docs/a.txt").path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0, fixedDate.timeIntervalSince1970, accuracy: 1, "modification date carried over")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: right.appendingPathComponent("docs").path)
        XCTAssertEqual(leftovers, ["a.txt"], "no partial files left behind")
    }

    func testCopyFolderCreatesFoldersAndSkipsIdenticalFiles() async throws {
        try write(left, "p/a.txt", "AAA")
        try write(left, "p/same.txt", "same")
        try write(right, "p/same.txt", "same")
        try write(left, "p/deep/er/b.txt", "BB")
        try FileManager.default.createDirectory(at: left.appendingPathComponent("p/empty"), withIntermediateDirectories: true)
        let (plan, report) = run(["p"], try await compare(), kind: .copy)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "p/a.txt"), "AAA")
        XCTAssertEqual(read(right, "p/deep/er/b.txt"), "BB")
        XCTAssertTrue(exists(right, "p/empty"))
        XCTAssertEqual(plan.identicalCount, 1)
        XCTAssertEqual(report.filesCopied, 2)
    }

    func testConflictReplaceTrashesTheOldFileFirst() async throws {
        try write(left, "a.txt", "NEW CONTENT")
        try write(right, "a.txt", "old")
        let (plan, report) = run(["a.txt"], try await compare(), kind: .copy, resolutions: ["a.txt": .replace])
        XCTAssertEqual(plan.conflicts.count, 1)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "a.txt"), "NEW CONTENT")
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["a.txt"], "the replaced file went to the Trash")
        XCTAssertTrue(trashed[0].path.hasPrefix(right.standardizedFileURL.path))
    }

    func testConflictSkipAndMissingAnswerLeaveBothFilesAlone() async throws {
        try write(left, "a.txt", "NEW CONTENT")
        try write(right, "a.txt", "old")
        try write(left, "b.txt", "NEW B CONTENT")
        try write(right, "b.txt", "oldb")
        let result = try await compare()
        let (_, report) = run(["a.txt", "b.txt"], result, kind: .copy, resolutions: ["a.txt": .skip])
        XCTAssertEqual(read(right, "a.txt"), "old")
        XCTAssertEqual(read(right, "b.txt"), "oldb", "an unanswered conflict is never overwritten")
        XCTAssertEqual(Set(report.skipped), ["a.txt", "b.txt"])
        XCTAssertTrue(trashed.isEmpty)
    }

    func testConflictKeepBothWritesACopyNextToIt() async throws {
        try write(left, "a.txt", "NEW CONTENT")
        try write(right, "a.txt", "old")
        try write(right, "a copy.txt", "already a copy")
        let (_, report) = run(["a.txt"], try await compare(), kind: .copy, resolutions: ["a.txt": .keepBoth])
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "a.txt"), "old")
        XCTAssertEqual(read(right, "a copy.txt"), "already a copy")
        XCTAssertEqual(read(right, "a copy 2.txt"), "NEW CONTENT")
        XCTAssertTrue(trashed.isEmpty)
    }

    func testMoveInsideOneVolumeRenames() async throws {
        try write(left, "m/a.txt", "AAA")
        let (_, report) = run(["m/a.txt"], try await compare(), kind: .move)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "m/a.txt"), "AAA")
        XCTAssertFalse(exists(left, "m/a.txt"))
        XCTAssertEqual(report.sourceRemoved, 1)
    }

    func testMoveAcrossVolumesCopiesVerifiesThenTrashesTheSource() async throws {
        try write(left, "m/a.txt", "AAA")
        let (_, report) = run(["m/a.txt"], try await compare(), kind: .move, renaming: false)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "m/a.txt"), "AAA")
        XCTAssertFalse(exists(left, "m/a.txt"))
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["a.txt"], "source went to the Trash, not deleted outright")
        XCTAssertTrue(trashed[0].path.hasPrefix(left.standardizedFileURL.path))
    }

    func testMoveFolderRemovesEmptiedSourceFoldersButKeepsSkippedFiles() async throws {
        try write(left, "dir/moved.txt", "M")
        try write(left, "dir/sub/also.txt", "A")
        try write(left, "dir/keep.txt", "NEW KEEP")
        try write(right, "dir/keep.txt", "old")
        let (_, report) = run(["dir"], try await compare(), kind: .move, resolutions: ["dir/keep.txt": .skip], renaming: false)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(right, "dir/moved.txt"), "M")
        XCTAssertEqual(read(right, "dir/sub/also.txt"), "A")
        XCTAssertFalse(exists(left, "dir/moved.txt"))
        XCTAssertFalse(exists(left, "dir/sub"), "emptied folder removed")
        XCTAssertEqual(read(left, "dir/keep.txt"), "NEW KEEP", "the skipped file stays where it was")
        XCTAssertTrue(exists(left, "dir"), "its folder stays too")
    }

    func testMoveEverythingRemovesTheSourceFolder() async throws {
        try write(left, "dir/a.txt", "A")
        try write(left, "dir/sub/b.txt", "B")
        let (_, report) = run(["dir"], try await compare(), kind: .move, renaming: false)
        XCTAssertTrue(report.succeeded)
        XCTAssertFalse(exists(left, "dir"))
        XCTAssertEqual(read(right, "dir/sub/b.txt"), "B")
    }

    func testMoveOfIdenticalFileOnlyRemovesTheSource() async throws {
        try write(left, "same.txt", "same")
        try write(right, "same.txt", "same")
        let (_, report) = run(["same.txt"], try await compare(), kind: .move)
        XCTAssertTrue(report.succeeded)
        XCTAssertFalse(exists(left, "same.txt"))
        XCTAssertEqual(read(right, "same.txt"), "same")
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["same.txt"])
    }

    func testRightToLeftCopy() async throws {
        try write(right, "r/x.txt", "X")
        let (_, report) = run(["r/x.txt"], try await compare(), direction: .rightToLeft, kind: .copy)
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(read(left, "r/x.txt"), "X")
    }

    func testCancelStopsBeforeTheNextFileAndLeavesNoPartials() async throws {
        for i in 0..<5 { try write(left, "c/f\(i).txt", String(repeating: "x", count: 100)) }
        var calls = 0
        let (_, report) = run(["c"], try await compare(), kind: .copy, isCancelled: { calls += 1; return calls > 4 })
        XCTAssertTrue(report.cancelled)
        XCTAssertLessThan(report.filesCopied, 5)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: right.appendingPathComponent("c").path)) ?? []
        XCTAssertTrue(names.allSatisfy { !$0.hasPrefix(".macdiskmap-partial") }, "\(names)")
    }

    func testFailureOnOneFileIsReportedAndTheRestContinue() async throws {
        try write(left, "e/a.txt", "A")
        try write(left, "e/b.txt", "B")
        let result = try await compare()
        // Something that isn't a folder where the target needs one: creating the file fails.
        try Data("blocker".utf8).write(to: right.appendingPathComponent("e"))
        let (_, report) = run(["e"], result, kind: .copy)
        XCTAssertFalse(report.succeeded)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(read(left, "e/a.txt"), "A", "source untouched")
    }

    func testFailedMoveNeverRemovesTheSource() async throws {
        try write(left, "e/a.txt", "A")
        let result = try await compare()
        try Data("blocker".utf8).write(to: right.appendingPathComponent("e"))
        let (_, report) = run(["e"], result, kind: .move, renaming: false)
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(read(left, "e/a.txt"), "A")
        XCTAssertTrue(trashed.isEmpty)
    }

    func testCopyPreservesPOSIXPermissions() async throws {
        try write(left, "run.sh", "#!/bin/sh\necho hi\n")
        let script = left.appendingPathComponent("run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let (_, report) = run(["run.sh"], try await compare(), kind: .copy)
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        let dest = right.appendingPathComponent("run.sh")
        let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o755)
    }

    func testBrokenSymlinkAtDestinationIsHandledSafely() throws {
        let (_, rightEP) = macEndpoints()
        let broken = right.appendingPathComponent("dangling.txt")
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nonexistent/target/file")

        // uniqueRelativePath recognizes the broken symlink as occupied.
        XCTAssertEqual(try rightEP.uniqueRelativePath(for: "dangling.txt"), "dangling copy.txt")

        // ensureFolder refuses to treat a broken symlink as an empty slot or directory.
        XCTAssertThrowsError(try rightEP.ensureFolder("dangling.txt", existing: nil))

        // store without replacing refuses to clobber the broken symlink.
        try write(left, "src.txt", "hello")
        let src = left.appendingPathComponent("src.txt")
        XCTAssertThrowsError(try rightEP.store(from: src, consume: false, relativePath: "dangling.txt",
                                               size: 5, modified: nil, replacing: nil,
                                               progress: { _ in }, isCancelled: { false }))

        // store with replacing trashes the broken symlink and writes the new file.
        let placeholder = TransferEntry(relativePath: "dangling.txt", name: "dangling.txt",
                                        side: CompareSide(url: broken, kind: .symbolicLink, logicalSize: 0,
                                                          allocatedSize: 0, modificationDate: nil, isReadable: true))
        let stored = try rightEP.store(from: src, consume: false, relativePath: "dangling.txt",
                                       size: 5, modified: nil, replacing: placeholder,
                                       progress: { _ in }, isCancelled: { false })
        XCTAssertEqual(stored, 5)
        XCTAssertEqual(read(right, "dangling.txt"), "hello")

        // moveHere with replacing also trashes a broken symlink before moving.
        let broken2 = right.appendingPathComponent("dangling2.txt")
        try FileManager.default.createSymbolicLink(atPath: broken2.path, withDestinationPath: "/nonexistent/target/file2")
        try write(left, "move.txt", "moved")
        let moveSrc = left.appendingPathComponent("move.txt")
        let moveEntry = TransferEntry(relativePath: "move.txt", name: "move.txt",
                                      side: CompareSide(url: moveSrc, kind: .file, logicalSize: 5,
                                                        allocatedSize: 5, modificationDate: nil, isReadable: true))
        let placeholder2 = TransferEntry(relativePath: "dangling2.txt", name: "dangling2.txt",
                                         side: CompareSide(url: broken2, kind: .symbolicLink, logicalSize: 0,
                                                           allocatedSize: 0, modificationDate: nil, isReadable: true))
        try rightEP.moveHere(moveEntry, relativePath: "dangling2.txt", replacing: placeholder2)
        XCTAssertEqual(read(right, "dangling2.txt"), "moved")
    }
}
