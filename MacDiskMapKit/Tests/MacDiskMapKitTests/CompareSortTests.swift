import XCTest
@testable import MacDiskMapKit

final class CompareSortTests: XCTestCase {
    let older = Date(timeIntervalSince1970: 1_600_000_000)
    let newer = Date(timeIntervalSince1970: 1_700_000_000)

    func file(_ size: Int64, date: Date? = nil) -> CompareSide {
        CompareSide(
            url: URL(fileURLWithPath: "/file"),
            kind: .file,
            logicalSize: size,
            allocatedSize: size,
            modificationDate: date,
            isReadable: true
        )
    }

    func folder(_ size: Int64, items: Int = 1, date: Date? = nil) -> CompareSide {
        CompareSide(
            url: URL(fileURLWithPath: "/folder"),
            kind: .directory,
            logicalSize: 0,
            allocatedSize: 0,
            modificationDate: date,
            isReadable: true,
            subtreeSize: size,
            itemCount: items
        )
    }

    func row(_ name: String, status: CompareStatus, left: CompareSide? = nil, right: CompareSide? = nil) -> CompareNode {
        CompareNode(relativePath: name, name: name, left: left, right: right, status: status)
    }

    func names(_ nodes: [CompareNode], _ sort: CompareSort) -> [String] {
        nodes.sorted { CompareSort.precedes($0, $1, sort: sort) }.map(\.name)
    }

    func testNameSortsLocalizedAndTogglesDirection() {
        let rows = [row("omega", status: .identical, left: file(1), right: file(1)),
                    row("Alpha", status: .identical, left: file(1), right: file(1)),
                    row("beta", status: .identical, left: file(1), right: file(1))]
        XCTAssertEqual(names(rows, CompareSort(field: .name, ascending: true)), ["Alpha", "beta", "omega"])
        XCTAssertEqual(names(rows, CompareSort(field: .name, ascending: false)), ["omega", "beta", "Alpha"])
    }

    func testStatusPutsDifferencesFirstThenIdentical() {
        let rows = [
            row("same", status: .identical, left: file(1), right: file(1)),
            row("right-only", status: .onlyInRight, right: file(2)),
            row("folder-same", status: .folderIdentical, left: folder(1), right: folder(1)),
            row("changed", status: .differentSize, left: file(3), right: file(4)),
            row("left-only", status: .onlyInLeft, left: file(5)),
            row("folder-diff", status: .folderWithDifferences, left: folder(6), right: folder(7)),
        ]
        XCTAssertEqual(
            names(rows, CompareSort(field: .status, ascending: true)),
            ["left-only", "right-only", "changed", "folder-diff", "folder-same", "same"]
        )
        XCTAssertEqual(
            names(rows, CompareSort(field: .status, ascending: false)).prefix(2).sorted(),
            ["folder-same", "same"]
        )
    }

    func testSizeUsesLargerOfBothByDefaultAndHonorsAChosenSide() {
        // a: left 10, right 100 → both=100, left=10, right=100
        // b: left 40, right 30  → both=40,  left=40, right=30
        // c: left 80 only       → all sides 80
        let a = row("a", status: .differentSize, left: file(10), right: file(100))
        let b = row("b", status: .differentSize, left: file(40), right: file(30))
        let c = row("c", status: .onlyInLeft, left: file(80))
        let rows = [a, b, c]
        XCTAssertEqual(names(rows, CompareSort(field: .size, ascending: false, side: .both)), ["a", "c", "b"])
        XCTAssertEqual(names(rows, CompareSort(field: .size, ascending: false, side: .left)), ["c", "b", "a"])
        XCTAssertEqual(names(rows, CompareSort(field: .size, ascending: false, side: .right)), ["a", "c", "b"])
        XCTAssertEqual(names(rows, CompareSort(field: .size, ascending: true, side: .both)), ["b", "c", "a"])
    }

    func testOneSidedRowsUseTheValueThatExistsWhenSortingByAMissingSide() {
        let leftOnly = row("left-only", status: .onlyInLeft, left: file(50))
        let rightOnly = row("right-only", status: .onlyInRight, right: file(20))
        let both = row("both", status: .identical, left: file(10), right: file(10))
        let rows = [leftOnly, rightOnly, both]
        // Sort by left: left-only 50, both 10, right-only falls back to 20
        XCTAssertEqual(names(rows, CompareSort(field: .size, ascending: false, side: .left)),
                       ["left-only", "right-only", "both"])
        // Sort by right: right-only 20, both 10, left-only falls back to 50
        XCTAssertEqual(names(rows, CompareSort(field: .size, ascending: false, side: .right)),
                       ["left-only", "right-only", "both"])
    }

    func testSizeDifferenceBiggestMismatchesFirst() {
        let close = row("close", status: .differentSize, left: file(100), right: file(110))
        let far = row("far", status: .differentSize, left: file(10), right: file(1000))
        let missing = row("missing", status: .onlyInLeft, left: file(200))
        let same = row("same", status: .identical, left: file(50), right: file(50))
        let rows = [close, far, missing, same]
        XCTAssertEqual(
            names(rows, CompareSort(field: .sizeDifference, ascending: false)),
            ["far", "missing", "close", "same"]
        )
        XCTAssertEqual(CompareSort.sizeDifference(of: missing), 200)
        XCTAssertEqual(CompareSort.sizeDifference(of: same), 0)
    }

    func testModifiedUsesNewerOfBothByDefaultAndHonorsAChosenSide() {
        let a = row("a", status: .differentDate, left: file(1, date: older), right: file(1, date: newer))
        let b = row("b", status: .differentDate, left: file(1, date: newer), right: file(1, date: older))
        let c = row("c", status: .onlyInLeft, left: file(1, date: older))
        let rows = [a, b, c]
        // both: a and b share the newer date, tie-break by name; c is older
        XCTAssertEqual(names(rows, CompareSort(field: .modificationDate, ascending: false, side: .both)), ["a", "b", "c"])
        XCTAssertEqual(names(rows, CompareSort(field: .modificationDate, ascending: false, side: .left)), ["b", "a", "c"])
        XCTAssertEqual(names(rows, CompareSort(field: .modificationDate, ascending: false, side: .right)), ["a", "b", "c"])
    }

    func testFoldersFirstKeepsDirectoriesAboveFilesRegardlessOfTheSortKey() {
        let fileA = row("aaa", status: .identical, left: file(9), right: file(9))
        let folderZ = row("zzz", status: .folderIdentical, left: folder(1), right: folder(1))
        let fileM = row("mmm", status: .identical, left: file(2), right: file(2))
        let folderB = row("bbb", status: .folderIdentical, left: folder(8), right: folder(8))
        let rows = [fileA, folderZ, fileM, folderB]
        XCTAssertEqual(
            names(rows, CompareSort(field: .name, ascending: true, foldersFirst: true)),
            ["bbb", "zzz", "aaa", "mmm"]
        )
        // Size descending, folders still first, then files by size.
        XCTAssertEqual(
            names(rows, CompareSort(field: .size, ascending: false, foldersFirst: true)),
            ["bbb", "zzz", "aaa", "mmm"]
        )
    }

    func testSortRecursivelyOrdersEveryFolderLevel() {
        let root = CompareNode(relativePath: "", name: "root", left: folder(100, items: 4), right: folder(100, items: 4), status: .folderWithDifferences)
        let photos = row("photos", status: .folderIdentical, left: folder(10), right: folder(10))
        let docs = row("docs", status: .folderWithDifferences, left: folder(40, items: 2), right: folder(40, items: 2))
        let zebra = CompareNode(relativePath: "docs/zebra", name: "zebra", left: file(3), right: file(3), status: .identical)
        let alpha = CompareNode(relativePath: "docs/alpha", name: "alpha", left: file(30), right: nil, status: .onlyInLeft)
        docs.append(child: zebra)
        docs.append(child: alpha)
        root.append(child: photos)
        root.append(child: docs)

        root.sortRecursively(CompareSort(field: .size, ascending: false))
        XCTAssertEqual(root.children.map(\.name), ["docs", "photos"])
        XCTAssertEqual(docs.children.map(\.name), ["alpha", "zebra"])

        root.sortRecursively(CompareSort(field: .name, ascending: true))
        XCTAssertEqual(root.children.map(\.name), ["docs", "photos"])
        XCTAssertEqual(docs.children.map(\.name), ["alpha", "zebra"])
    }
}
