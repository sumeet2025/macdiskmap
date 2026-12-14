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
