import XCTest
@testable import MacDiskMapKit

final class CompareGutterTests: XCTestCase {
    let older = Date(timeIntervalSince1970: 1_600_000_000)
    /// 3 days later.
    let newer: Date = Date(timeIntervalSince1970: 1_600_000_000 + 3 * 86_400)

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

    func folder(_ size: Int64) -> CompareSide {
        CompareSide(
            url: URL(fileURLWithPath: "/folder"),
            kind: .directory,
            logicalSize: 0,
            allocatedSize: 0,
            modificationDate: nil,
            isReadable: true,
            subtreeSize: size,
            itemCount: 2
        )
    }

    func node(_ status: CompareStatus, left: CompareSide? = nil, right: CompareSide? = nil) -> CompareNode {
        CompareNode(relativePath: "item", name: "item", left: left, right: right, status: status)
    }

    func testOnlyOnOneSidePointsAtThatSide() {
        let left = CompareGutter.info(for: node(.onlyInLeft, left: file(10)))
        XCTAssertEqual(left.marker, .onlyLeft)
        XCTAssertEqual(left.tooltip, "Only on left")

        let right = CompareGutter.info(for: node(.onlyInRight, right: file(10)))
        XCTAssertEqual(right.marker, .onlyRight)
        XCTAssertEqual(right.tooltip, "Only on right")
    }

    func testIdenticalIsMutedEqual() {
        let fileInfo = CompareGutter.info(for: node(.identical, left: file(10), right: file(10)))
        XCTAssertEqual(fileInfo.marker, .identical)
        XCTAssertEqual(fileInfo.tooltip, "Identical")

        let folderInfo = CompareGutter.info(for: node(.folderIdentical, left: folder(10), right: folder(10)))
        XCTAssertEqual(folderInfo.marker, .identical)
        XCTAssertEqual(folderInfo.tooltip, "Identical folder")
    }

    func testFolderAggregateUsesContainsDifferences() {
        let info = CompareGutter.info(for: node(.folderWithDifferences, left: folder(40), right: folder(10)))
        XCTAssertEqual(info.marker, .different)
        XCTAssertEqual(info.tooltip, "Folder contains differences")
    }

    func testSizeDifferencePointsAtTheLargerSideAndNamesBothSizes() {
        let rightLarger = CompareGutter.info(for: node(.differentSize, left: file(980_000), right: file(1_200_000)))
        XCTAssertEqual(rightLarger.marker, .pointsRight)
        XCTAssertEqual(rightLarger.tooltip, "Sizes differ: \(SizeFormatter.string(980_000)) vs \(SizeFormatter.string(1_200_000))")

        let leftLarger = CompareGutter.info(for: node(.differentSize, left: file(1_200_000), right: file(980_000)))
        XCTAssertEqual(leftLarger.marker, .pointsLeft)
    }

    func testDateDifferencePointsAtTheNewerSide() {
        let rightNewer = CompareGutter.info(for: node(.differentDate, left: file(10, date: older), right: file(10, date: newer)))
        XCTAssertEqual(rightNewer.marker, .pointsRight)
        XCTAssertEqual(rightNewer.tooltip, "Right is newer by 3 days")

        let leftNewer = CompareGutter.info(for: node(.differentDate, left: file(10, date: newer), right: file(10, date: older)))
        XCTAssertEqual(leftNewer.marker, .pointsLeft)
        XCTAssertEqual(leftNewer.tooltip, "Left is newer by 3 days")
    }

    func testDurationPhraseUsesWholeUnits() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(CompareGutter.durationPhrase(from: start, to: start.addingTimeInterval(2)), "2 seconds")
        XCTAssertEqual(CompareGutter.durationPhrase(from: start, to: start.addingTimeInterval(60)), "1 minute")
        XCTAssertEqual(CompareGutter.durationPhrase(from: start, to: start.addingTimeInterval(3 * 3_600)), "3 hours")
        XCTAssertEqual(CompareGutter.durationPhrase(from: start, to: start.addingTimeInterval(86_400)), "1 day")
    }

    func testTypeAndContentTooltips() {
        let types = CompareGutter.info(for: node(
            .typeMismatch,
            left: file(10),
            right: folder(10)
        ))
        XCTAssertEqual(types.marker, .different)
        XCTAssertEqual(types.tooltip, "Different types (file vs folder)")

        let content = CompareGutter.info(for: node(.differentContent, left: file(10), right: file(10)))
        XCTAssertEqual(content.tooltip, "Content differs")
        XCTAssertEqual(content.marker, .different)
    }
}
