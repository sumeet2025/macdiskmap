import XCTest
@testable import MacDiskMapKit

final class IgnoreRulesTests: XCTestCase {
    let rules = IgnoreRules.defaults

    func testDefaultPatternsIgnoreFinderAndWindowsJunk() {
        XCTAssertTrue(rules.matches(".DS_Store"))
        XCTAssertTrue(rules.matches(".ds_store"))
        XCTAssertTrue(rules.matches("._hidden"))
        XCTAssertTrue(rules.matches("._file.txt"))
        XCTAssertTrue(rules.matches(".Spotlight-V100"))
        XCTAssertTrue(rules.matches(".Trashes"))
        XCTAssertTrue(rules.matches(".fseventsd"))
        XCTAssertTrue(rules.matches(".TemporaryItems"))
        XCTAssertTrue(rules.matches(".DocumentRevisions-V100"))
        XCTAssertTrue(rules.matches("Thumbs.db"))
        XCTAssertTrue(rules.matches("thumbs.DB"))
        XCTAssertTrue(rules.matches("desktop.ini"))
        XCTAssertTrue(rules.matches(".localized"))
        XCTAssertTrue(rules.matches("Icon\r"))
        XCTAssertFalse(rules.matches("Photos"))
        XCTAssertFalse(rules.matches("document.pdf"))
        XCTAssertFalse(rules.matches("DS_Store"))
    }

    func testDisabledRulesMatchNothing() {
        var off = IgnoreRules.defaults
        off.isEnabled = false
        XCTAssertFalse(off.matches(".DS_Store"))
    }

    func testExtensionShorthandAndGlobs() {
        XCTAssertTrue(IgnoreRules.isExtensionShorthand(".log"))
        XCTAssertTrue(IgnoreRules.isExtensionShorthand(".tmp"))
        XCTAssertFalse(IgnoreRules.isExtensionShorthand(".DS_Store"))
        XCTAssertFalse(IgnoreRules.isExtensionShorthand(".Trashes"))
        XCTAssertFalse(IgnoreRules.isExtensionShorthand(".localized"))
        XCTAssertFalse(IgnoreRules.isExtensionShorthand("*.log"))

        let logs = IgnoreRules(isEnabled: true, patterns: [".log"])
        XCTAssertTrue(logs.matches("error.log"))
        XCTAssertTrue(logs.matches("ERROR.LOG"))
        XCTAssertTrue(logs.matches(".log"))
        XCTAssertFalse(logs.matches("error.log.bak"))
        XCTAssertFalse(logs.matches("login"))

        let tmp = IgnoreRules(isEnabled: true, patterns: ["*.tmp", "*~", "*.part", "*.crdownload"])
        XCTAssertTrue(tmp.matches("file.tmp"))
        XCTAssertTrue(tmp.matches("notes~"))
        XCTAssertTrue(tmp.matches("video.part"))
        XCTAssertTrue(tmp.matches("file.crdownload"))
        XCTAssertFalse(tmp.matches("file.tmp.keep"))
    }

    func testTypedCarriageReturnEscapeMatchesIconFile() {
        let rules = IgnoreRules(isEnabled: true, patterns: [#"Icon\r"#])
        XCTAssertTrue(rules.matches("Icon\r"))
        XCTAssertEqual(IgnoreRules.displayString("Icon\r"), #"Icon\r"#)
        XCTAssertEqual(IgnoreRules.normalized(#"Icon\r"#), "Icon\r")
    }

    func testCompareSkipsIgnoredNamesAndCountsThem() async throws {
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        func tree(_ base: String, _ files: [(String, Int64)]) -> FileNode {
            let root = FileNode(url: URL(string: base)!, name: "root", kind: .directory, deviceID: 1, inode: 0)
            for (name, size) in files {
                let node = FileNode(url: root.url.appendingPathComponent(name), name: name, kind: .file, deviceID: 1, inode: 0)
                node.ownLogicalSize = size
                node.ownAllocatedSize = size
                node.modificationDate = old
                root.append(child: node)
            }
            // A junk folder with a file inside should be skipped as one ignored item.
            let trash = FileNode(url: root.url.appendingPathComponent(".Trashes"), name: ".Trashes", kind: .directory, deviceID: 1, inode: 0)
            let inside = FileNode(url: trash.url.appendingPathComponent("old"), name: "old", kind: .file, deviceID: 1, inode: 0)
            inside.ownLogicalSize = 99
            trash.append(child: inside)
            trash.aggregate()
            root.append(child: trash)
            root.aggregate()
            return root
        }
        let left = tree("file:///left/", [(".DS_Store", 8), ("photo.jpg", 100), ("notes.tmp", 4)])
        let right = tree("file:///right/", [("photo.jpg", 100)])

        var options = CompareOptions(mode: .size)
        options.ignore = IgnoreRules(isEnabled: true, patterns: IgnoreRules.defaultPatterns + ["*.tmp"])
        let ignored = try await FolderComparer().compare(leftTree: left, rightTree: right, options: options)
        XCTAssertEqual(ignored.summary.differenceCount, 0)
        XCTAssertEqual(ignored.summary.ignoredCount, 3) // .DS_Store, notes.tmp, .Trashes (not "old")
        XCTAssertEqual(Set(ignored.root.children.map(\.name)), Set([".DS_Store", "photo.jpg", "notes.tmp", ".Trashes"]))
        XCTAssertTrue(ignored.root.children.filter { $0.status == .ignored }.allSatisfy { $0.children.isEmpty })
        XCTAssertEqual(ignored.root.status, .folderIdentical)

        var raw = CompareOptions(mode: .size)
        raw.ignore = .disabled
        let shown = try await FolderComparer().compare(leftTree: left, rightTree: right, options: raw)
        XCTAssertGreaterThan(shown.summary.differenceCount, 0)
        XCTAssertEqual(shown.summary.ignoredCount, 0)
        XCTAssertEqual(shown.root.children.first { $0.name == ".DS_Store" }?.status, .onlyInLeft)
    }

    func testTransferPlannerSkipsIgnoredChildrenOfAFolder() {
        let leftFolder = CompareSide(
            url: URL(fileURLWithPath: "/left/docs"),
            kind: .directory, logicalSize: 0, allocatedSize: 0,
            modificationDate: nil, isReadable: true, subtreeSize: 50, itemCount: 2
        )
        let leftFile = CompareSide(
            url: URL(fileURLWithPath: "/left/docs/a.txt"),
            kind: .file, logicalSize: 50, allocatedSize: 50,
            modificationDate: nil, isReadable: true
        )
        let leftJunk = CompareSide(
            url: URL(fileURLWithPath: "/left/docs/.DS_Store"),
            kind: .file, logicalSize: 8, allocatedSize: 8,
            modificationDate: nil, isReadable: true
        )
        let docs = CompareNode(relativePath: "docs", name: "docs", left: leftFolder, right: nil, status: .onlyInLeft)
        let file = CompareNode(relativePath: "docs/a.txt", name: "a.txt", left: leftFile, right: nil, status: .onlyInLeft)
        let junk = CompareNode(relativePath: "docs/.DS_Store", name: ".DS_Store", left: leftJunk, right: nil, status: .ignored)
        docs.append(child: file)
        docs.append(child: junk)

        let plan = TransferPlanner.plan(nodes: [docs], direction: .leftToRight, kind: .copy)
        XCTAssertEqual(plan.copyItems.map(\.source.name), ["a.txt"])
        XCTAssertFalse(plan.items.contains { $0.source.name == ".DS_Store" })
    }

    func testGroupHelpersAddAndRemoveWithoutDuplicates() {
        var rules = IgnoreRules(isEnabled: true, patterns: [".DS_Store"])
        rules.set(group: IgnoreRules.logs, included: true)
        XCTAssertTrue(rules.contains(group: IgnoreRules.logs))
        rules.set(group: IgnoreRules.logs, included: true)
        XCTAssertEqual(rules.patterns.filter { IgnoreRules.normalized($0).lowercased() == "*.log" }.count, 1)
        rules.set(group: IgnoreRules.logs, included: false)
        XCTAssertFalse(rules.contains(pattern: "*.log"))
        XCTAssertTrue(rules.contains(pattern: ".DS_Store"))
    }

    func testScanOptionsCanOmitIgnoredNames() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("macdiskmap-ignore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data("keep".utf8).write(to: temp.appendingPathComponent("keep.txt"))
        try Data("junk".utf8).write(to: temp.appendingPathComponent(".DS_Store"))
        var options = ScanOptions()
        options.ignore = .defaults
        let result = try await DiskScanner().scan(root: temp, options: options)
        XCTAssertEqual(result.root.children.map(\.name), ["keep.txt"])
    }
}
