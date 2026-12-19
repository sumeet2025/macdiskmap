import XCTest
@testable import MacDiskMapKit

final class CleanupFilterTests: XCTestCase {
    private var home: URL!
    private let now = Date()

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ relative: String, bytes: Int, ageDays: Double = 0) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        if ageDays > 0 {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ageDays * 86_400)], ofItemAtPath: url.path)
        }
    }

    private func scan() async throws -> FileNode { try await DiskScanner().scan(root: home).root }
    private var classifier: SafetyClassifier { SafetyClassifier(homeDirectory: home.path) }
    private var categorizer: CleanupCategorizer { CleanupCategorizer(homeDirectory: home.path) }

    private func apply(_ filter: CleanupFilter, _ root: FileNode, duplicates: Set<String>? = nil) throws -> CleanupFilterResult {
        try XCTUnwrap(CleanupFilterEngine.apply(filter, to: root, classifier: classifier, mode: .logical,
                                                duplicatePaths: duplicates, categorizer: categorizer, now: now))
    }

    private func names(_ result: CleanupFilterResult, in root: FileNode) -> [String] {
        result.matches.map { String($0.path.dropFirst(root.url.path.count + 1)) }
    }

    private func visibleNames(_ result: CleanupFilterResult, in root: FileNode) -> Set<String> {
        Set(result.visibleIDs.compactMap { root.node(withID: $0) }.map { String($0.url.path.dropFirst(root.url.path.count + 1)) })
    }

    private func makeTree() throws {
        try write("Library/Caches/com.app/a.db", bytes: 3000)
        try write("Library/Caches/com.app/node_modules/x.js", bytes: 500)
        try write("Library/Logs/old.log", bytes: 1000)
        try write("Library/Keychains/login.keychain-db", bytes: 4000)
        try write("Library/Developer/Xcode/DerivedData/App-abc/Build/x.o", bytes: 700)
        try write("Library/Developer/Xcode/iOS DeviceSupport/iPhone/s", bytes: 600)
        try write("Library/Developer/CoreSimulator/Caches/c", bytes: 300)
        try write("Library/Application Support/MobileSync/Backup/dev1/Manifest.db", bytes: 800)
        try write("Projects/site/node_modules/pkg/index.js", bytes: 2000)
        try write("Projects/site/index.html", bytes: 100)
        try write("Projects/py/__pycache__/m.pyc", bytes: 50)
        try write("Projects/swift/.build/debug/bin", bytes: 60)
        try write("Documents/report.pdf", bytes: 9000)
        try write("Downloads/old.zip", bytes: 500, ageDays: 400)
        try write("Downloads/new.txt", bytes: 20)
        try write("Downloads/Setup.pkg", bytes: 300)
        try write("Downloads/Xcode.xip", bytes: 200)
        try write("Images/ubuntu.dmg", bytes: 400)
        try write(".Trash/gone.txt", bytes: 70)
    }

    func testCategories() async throws {
        try makeTree()
        let root = try await scan()
        func cats(_ path: String) -> Set<CleanupCategory> {
            categorizer.categories(of: root.node(atRelativePath: path)!, sizeMode: .logical, now: now)
        }
        XCTAssertEqual(cats("Library/Caches/com.app/a.db"), [.caches])
        XCTAssertEqual(cats("Library/Developer/CoreSimulator/Caches"), [.developerLeftovers])
        XCTAssertEqual(cats("Library/Developer/Xcode/iOS DeviceSupport/iPhone/s"), [.developerLeftovers])
        XCTAssertEqual(cats("Projects/site/node_modules/pkg/index.js"), [.developerLeftovers])
        XCTAssertEqual(cats("Projects/swift/.build"), [.developerLeftovers])
        XCTAssertEqual(cats("Library/Logs/old.log"), [.logsAndCrashes])
        XCTAssertEqual(cats("Downloads/Setup.pkg"), [.installers])
        XCTAssertEqual(cats("Images/ubuntu.dmg"), [.installers])
        XCTAssertEqual(cats("Downloads/old.zip"), [.downloads, .oldFiles])
        XCTAssertEqual(cats("Downloads/new.txt"), [])
        XCTAssertEqual(cats(".Trash/gone.txt"), [.trash])
        XCTAssertEqual(cats("Library/Application Support/MobileSync/Backup/dev1"), [.deviceBackups])
        XCTAssertEqual(cats("Documents/report.pdf"), [])
    }

    func testLargeFilesUseThreshold() async throws {
        try write("big.bin", bytes: 5000)
        try write("small.bin", bytes: 100)
        let root = try await scan()
        let strict = CleanupCategorizer(homeDirectory: home.path, thresholds: CleanupThresholds(largeFileBytes: 1000))
        XCTAssertTrue(strict.categories(of: root.node(atRelativePath: "big.bin")!, sizeMode: .logical).contains(.largeFiles))
        XCTAssertFalse(strict.categories(of: root.node(atRelativePath: "small.bin")!, sizeMode: .logical).contains(.largeFiles))
        // Default is 100 MB, so neither counts.
        XCTAssertFalse(categorizer.categories(of: root.node(atRelativePath: "big.bin")!, sizeMode: .logical).contains(.largeFiles))
        XCTAssertEqual(CleanupThresholds.standard.largeFileBytes, 100 * 1024 * 1024)
    }

    func testSafeToCleanMatchesReclaimItems() async throws {
        try makeTree()
        let root = try await scan()
        let result = try apply(.safeToClean, root)
        let reclaim = try XCTUnwrap(ReclaimEstimator.safeItems(in: root, classifier: classifier, mode: .logical))
        XCTAssertEqual(Set(result.matches.map(\.path)), Set(reclaim.map(\.path)))
        XCTAssertEqual(result.totalBytes, reclaim.reduce(0) { $0 + $1.size })
    }

    func testNestedMatchesCountOnce() async throws {
        try makeTree()
        let root = try await scan()
        let result = try apply(.category(.developerLeftovers), root)
        XCTAssertEqual(Set(names(result, in: root)), Set(["Projects/site/node_modules", "Library/Developer/Xcode/DerivedData",
                                                 "Library/Developer/Xcode/iOS DeviceSupport",
                                                 "Library/Developer/CoreSimulator/Caches", "Projects/swift/.build",
                                                 "Projects/py/__pycache__", "Library/Caches/com.app/node_modules"]))
        XCTAssertEqual(result.totalBytes, 2000 + 700 + 600 + 300 + 60 + 50 + 500)
    }

    func testContainersStayVisibleAndOthersAreHidden() async throws {
        try makeTree()
        let root = try await scan()
        let result = try apply(.category(.developerLeftovers), root)
        let visible = visibleNames(result, in: root)
        XCTAssertTrue(visible.contains("Projects"))
        XCTAssertTrue(visible.contains("Projects/site"))
        XCTAssertTrue(visible.contains("Library/Developer/Xcode"))
        XCTAssertFalse(visible.contains("Documents"))
        XCTAssertFalse(visible.contains("Projects/site/index.html"))
        // Inside a match everything is shown.
        XCTAssertTrue(visible.contains("Projects/site/node_modules/pkg/index.js"))
        let projects = root.node(atRelativePath: "Projects")!
        XCTAssertEqual(result.displayedSize(projects, mode: .logical), 2000 + 50 + 60)
        XCTAssertEqual(result.visibleChildren(of: projects).map(\.name).sorted(), ["py", "site", "swift"])
        XCTAssertFalse(result.isMatchOrInside(projects))
        XCTAssertTrue(result.isMatchOrInside(root.node(atRelativePath: "Projects/site/node_modules/pkg")!))
    }

    func testCheckFirstIncludesDownloadsButNotProtected() async throws {
        try makeTree()
        let root = try await scan()
        let result = try apply(.checkFirst, root)
        let list = names(result, in: root)
        XCTAssertTrue(list.contains("Downloads"))
        XCTAssertTrue(list.contains("Images/ubuntu.dmg"))
        XCTAssertFalse(list.contains("Library/Keychains"))
        XCTAssertFalse(list.contains { $0.hasPrefix("Library/Caches") })
    }

    func testDownloadsAreOldOrLargeFilesOnly() async throws {
        try makeTree()
        let root = try await scan()
        let result = try apply(.category(.downloads), root)
        XCTAssertEqual(Set(names(result, in: root)), Set(["Downloads/old.zip"]))
        XCTAssertEqual(result.totalBytes, 500)
    }

    func testDuplicatesNeedASearch() async throws {
        try makeTree()
        let root = try await scan()
        let pending = try apply(.category(.duplicates), root)
        XCTAssertTrue(pending.needsDuplicateSearch)
        XCTAssertTrue(pending.matches.isEmpty)

        let a = root.node(atRelativePath: "Downloads/Setup.pkg")!.id
        let b = root.node(atRelativePath: "Documents/report.pdf")!.id
        let done = try apply(.category(.duplicates), root, duplicates: [a, b])
        XCTAssertFalse(done.needsDuplicateSearch)
        XCTAssertEqual(names(done, in: root), ["Documents/report.pdf", "Downloads/Setup.pkg"])
        XCTAssertEqual(done.totalBytes, 9300)
        XCTAssertTrue(visibleNames(done, in: root).contains("Downloads"))
        XCTAssertFalse(visibleNames(done, in: root).contains("Projects"))
    }

    func testAllChangesNothing() async throws {
        try makeTree()
        let root = try await scan()
        let before = root.children.map(\.id)
        let result = try apply(.all, root)
        XCTAssertFalse(result.filter.isActive)
        XCTAssertEqual(result.totalBytes, root.logicalSize)
        XCTAssertEqual(root.children.map(\.id), before)
    }

    func testCancel() async throws {
        try write("Library/Caches/a", bytes: 10)
        let root = try await scan()
        XCTAssertNil(CleanupFilterEngine.apply(.safeToClean, to: root, classifier: classifier, mode: .logical,
                                               isCancelled: { true }))
    }
}


extension CleanupFilterTests {
    func testScanningStartupDiskStillFilters() throws {
        let root = ReclaimEstimatorTests.startupDiskTree()
        let result = try XCTUnwrap(CleanupFilterEngine.apply(.safeToClean, to: root, classifier: SafetyClassifier(homeDirectory: "/Users/me"),
                                                            mode: .logical))
        // "/" itself is protected, but caches under /Users are still found; nothing under /System is offered.
        XCTAssertEqual(result.matches.map(\.path), ["/Users/me/Library/Caches"])
        XCTAssertEqual(result.totalBytes, 3000)
        XCTAssertTrue(result.visibleIDs.contains("/Users"))
        XCTAssertFalse(result.visibleIDs.contains("/System"))

        let caches = try XCTUnwrap(CleanupFilterEngine.apply(.category(.caches), to: root, classifier: SafetyClassifier(homeDirectory: "/Users/me"),
                                                            mode: .logical))
        XCTAssertEqual(caches.matches.map(\.path), ["/Users/me/Library/Caches"])
    }
}
