import XCTest
@testable import MacDiskMapKit

final class ReclaimEstimatorTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("reclaim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ relative: String, bytes: Int) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    func testListsTopMostGreenItemsOnly() async throws {
        try write("Library/Caches/com.app/a.db", bytes: 3000)
        try write("Library/Caches/com.app/node_modules/x.js", bytes: 500)
        try write("Library/Logs/old.log", bytes: 1000)
        try write("Library/Keychains/login.keychain-db", bytes: 4000)
        try write("Projects/site/node_modules/pkg/index.js", bytes: 2000)
        try write("Projects/site/index.html", bytes: 100)
        try write("Documents/report.pdf", bytes: 9000)
        let root = try await DiskScanner().scan(root: home).root
        let classifier = SafetyClassifier(homeDirectory: home.path)

        let items = try XCTUnwrap(ReclaimEstimator.safeItems(in: root, classifier: classifier, mode: .logical))
        XCTAssertEqual(items.map(\.name), ["Caches", "node_modules", "Logs"])
        XCTAssertEqual(items.map(\.size), [3500, 2000, 1000])
        XCTAssertFalse(items[0].why.isEmpty)
    }

    func testCancel() async throws {
        try write("Library/Caches/a", bytes: 10)
        let root = try await DiskScanner().scan(root: home).root
        XCTAssertNil(ReclaimEstimator.safeItems(in: root, classifier: SafetyClassifier(homeDirectory: home.path),
                                                mode: .logical, isCancelled: { true }))
    }

    func testDuplicatesInsideGreenAreasArentCountedTwice() {
        let group = DuplicateGroup(id: "a", size: 100, files: [
            DuplicateFile(path: "/u/Documents/a.jpg", size: 100, modificationDate: nil),
            DuplicateFile(path: "/u/Desktop/a.jpg", size: 100, modificationDate: nil),
            DuplicateFile(path: "/u/Library/Caches/a.jpg", size: 100, modificationDate: nil),
        ])
        let allInside = DuplicateGroup(id: "b", size: 50, files: [
            DuplicateFile(path: "/u/Library/Caches/x/b", size: 50, modificationDate: nil),
            DuplicateFile(path: "/u/Library/Caches/y/b", size: 50, modificationDate: nil),
        ])
        XCTAssertEqual(ReclaimEstimator.duplicateBytes([group, allInside], excludingUnder: []), 250)
        // The cache copy is already in the green total; one of the other two can still go.
        XCTAssertEqual(ReclaimEstimator.duplicateBytes([group, allInside], excludingUnder: ["/u/Library/Caches"]), 100)
        // "/u/Library/CachesOld" isn't inside "/u/Library/Caches".
        let lookalike = DuplicateGroup(id: "c", size: 10, files: [
            DuplicateFile(path: "/u/Library/CachesOld/c", size: 10, modificationDate: nil),
            DuplicateFile(path: "/u/Documents/c", size: 10, modificationDate: nil),
        ])
        XCTAssertEqual(ReclaimEstimator.duplicateBytes([lookalike], excludingUnder: ["/u/Library/Caches"]), 10)
    }

    func testTotal() {
        XCTAssertEqual(ReclaimEstimate(safeBytes: 10, duplicateBytes: nil, vaultBytes: 5).totalBytes, 15)
        XCTAssertEqual(ReclaimEstimate(safeBytes: 10, duplicateBytes: 20, vaultBytes: 5).totalBytes, 35)
    }

    func testUncachedClassifyMatchesCached() {
        let classifier = SafetyClassifier(homeDirectory: "/Users/sam")
        XCTAssertEqual(classifier.classify("/Users/sam/Library/Caches/x", remember: false),
                       classifier.classify("/Users/sam/Library/Caches/x"))
    }
}

extension ReclaimEstimatorTests {
    /// Builds a tree with absolute paths such as "/", like a scan of the startup disk.
    static func startupDiskTree() -> FileNode {
        func dir(_ path: String) -> FileNode {
            FileNode(url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent, kind: .directory, deviceID: 1, inode: 0)
        }
        func file(_ path: String, _ size: Int64) -> FileNode {
            let node = FileNode(url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent, kind: .file, deviceID: 1, inode: 0)
            node.ownLogicalSize = size
            node.ownAllocatedSize = size
            return node
        }
        let root = dir("/")
        let users = dir("/Users"), me = dir("/Users/me"), userLibrary = dir("/Users/me/Library")
        let userCaches = dir("/Users/me/Library/Caches")
        userCaches.append(child: file("/Users/me/Library/Caches/foo", 3000))
        userLibrary.append(child: userCaches)
        me.append(child: userLibrary)
        users.append(child: me)
        let system = dir("/System"), systemLibrary = dir("/System/Library"), systemCaches = dir("/System/Library/Caches")
        systemCaches.append(child: file("/System/Library/Caches/bar", 5000))
        systemLibrary.append(child: systemCaches)
        system.append(child: systemLibrary)
        root.append(child: users)
        root.append(child: system)
        root.aggregate()
        return root
    }

    func testScanningStartupDiskStillFindsSafeItems() throws {
        let root = ReclaimEstimatorTests.startupDiskTree()
        let classifier = SafetyClassifier(homeDirectory: "/Users/me")
        XCTAssertEqual(classifier.classify("/").rule?.locked, true)
        let items = try XCTUnwrap(ReclaimEstimator.safeItems(in: root, classifier: classifier, mode: .logical))
        // "/" itself is protected, but caches under /Users are still found; nothing under /System is offered.
        XCTAssertEqual(items.map(\.path), ["/Users/me/Library/Caches"])
        XCTAssertEqual(items.map(\.size), [3000])
    }

    func testScanningSystemFolderOffersNothing() throws {
        let root = ReclaimEstimatorTests.startupDiskTree()
        let system = try XCTUnwrap(root.children.first { $0.name == "System" })
        let items = try XCTUnwrap(ReclaimEstimator.safeItems(in: system, classifier: SafetyClassifier(homeDirectory: "/Users/me"), mode: .logical))
        XCTAssertTrue(items.isEmpty)
    }

    func testSafeItemsScalesToLargeTree() throws {
        func dir(_ path: String) -> FileNode {
            FileNode(url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent, kind: .directory, deviceID: 1, inode: 0)
        }
        func file(_ path: String, _ size: Int64) -> FileNode {
            let node = FileNode(url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent, kind: .file, deviceID: 1, inode: 0)
            node.ownLogicalSize = size
            node.ownAllocatedSize = size
            return node
        }
        let root = dir("/")
        let users = dir("/Users"), me = dir("/Users/me"), docs = dir("/Users/me/Documents")
        let lib = dir("/Users/me/Library"), caches = dir("/Users/me/Library/Caches")
        caches.append(child: file("/Users/me/Library/Caches/cache.db", 4096))
        lib.append(child: caches)
        for i in 0..<200 {
            let folder = dir("/Users/me/Documents/Folder_\(i)")
            for j in 0..<500 {
                folder.append(child: file("/Users/me/Documents/Folder_\(i)/File_\(j).txt", 100))
            }
            docs.append(child: folder)
        }
        me.append(child: docs)
        me.append(child: lib)
        users.append(child: me)
        root.append(child: users)
        root.aggregate()

        let classifier = SafetyClassifier(homeDirectory: "/Users/me")
        let start = Date()
        let items = try XCTUnwrap(ReclaimEstimator.safeItems(in: root, classifier: classifier, mode: .allocated))
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(items.map(\.path), ["/Users/me/Library/Caches"])
        XCTAssertLessThan(elapsed, 2.0, "100k-node safeItems sweep took \(elapsed)s")
    }

    func testVaultBytesScopedToScanRoot() {
        let batch = UUID()
        let homeVault = "/Users/sam/.MacDiskMapVault"
        let usbVault = "/Volumes/USB/.MacDiskMapVault"
        let items = [
            VaultItem(batchID: batch, originalPath: "/Users/sam/Downloads/a.zip", volumeRelativePath: "Users/sam/Downloads/a.zip",
                      deletedAt: Date(), size: 100, isDirectory: false, vaultRoot: homeVault),
            VaultItem(batchID: batch, originalPath: "/Users/sam/Downloads2/b.zip", volumeRelativePath: "Users/sam/Downloads2/b.zip",
                      deletedAt: Date(), size: 200, isDirectory: false, vaultRoot: homeVault),
            VaultItem(batchID: batch, originalPath: "/Users/sam/Movies/big.mov", volumeRelativePath: "Users/sam/Movies/big.mov",
                      deletedAt: Date(), size: 5_000, isDirectory: false, vaultRoot: homeVault),
            VaultItem(batchID: batch, originalPath: "/Volumes/USB/backup.dmg", volumeRelativePath: "backup.dmg",
                      deletedAt: Date(), size: 9_000, isDirectory: false, vaultRoot: usbVault)
        ]

        // Subfolder scan only counts items under that exact folder, not sibling prefixes or other volumes.
        XCTAssertEqual(ReclaimEstimator.vaultBytes(for: items, under: "/Users/sam/Downloads", homeVaultRoot: homeVault), 100)
        // External volume scan only counts items from that volume.
        XCTAssertEqual(ReclaimEstimator.vaultBytes(for: items, under: "/Volumes/USB", homeVaultRoot: homeVault), 9_000)
        // Startup disk scan counts startup-disk vault items and excludes external-volume vaults.
        XCTAssertEqual(ReclaimEstimator.vaultBytes(for: items, under: "/", homeVaultRoot: homeVault), 5_300)
    }
}
