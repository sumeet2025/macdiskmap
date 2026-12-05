import XCTest
@testable import MacDiskMapKit

final class TreemapTests: XCTestCase {
    let bounds = LayoutRect(x: 0, y: 0, width: 800, height: 500)

    func testAreasAreProportionalToWeights() {
        let weights: [Double] = [600, 300, 150, 80, 40, 20, 10, 6, 3, 1]
        let rects = TreemapLayout.squarified(weights: weights, in: bounds)
        let total = weights.reduce(0, +)
        XCTAssertEqual(rects.count, weights.count)
        for (w, r) in zip(weights, rects) {
            XCTAssertEqual(r.area, bounds.area * w / total, accuracy: bounds.area * 1e-6)
        }
    }

    func testTilesFillBoundsWithoutOverlap() {
        let weights: [Double] = [10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 1, 1]
        let rects = TreemapLayout.squarified(weights: weights, in: bounds)
        let sum = rects.reduce(0.0) { $0 + $1.area }
        XCTAssertEqual(sum, bounds.area, accuracy: bounds.area * 1e-6)

        for r in rects {
            XCTAssertGreaterThanOrEqual(r.x, -1e-6)
            XCTAssertGreaterThanOrEqual(r.y, -1e-6)
            XCTAssertLessThanOrEqual(r.maxX, bounds.maxX + 1e-6)
            XCTAssertLessThanOrEqual(r.maxY, bounds.maxY + 1e-6)
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let a = rects[i], b = rects[j]
                let overlapW = min(a.maxX, b.maxX) - max(a.x, b.x)
                let overlapH = min(a.maxY, b.maxY) - max(a.y, b.y)
                if overlapW > 1e-6 && overlapH > 1e-6 {
                    XCTFail("tiles \(i) and \(j) overlap")
                }
            }
        }
    }

    func testOrderIsPreservedForSortedInput() {
        // With descending input, the largest tile is placed first, at the top-left.
        let rects = TreemapLayout.squarified(weights: [50, 30, 20], in: bounds)
        XCTAssertEqual(rects[0].x, 0, accuracy: 1e-9)
        XCTAssertEqual(rects[0].y, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(rects[0].area, rects[1].area)
        XCTAssertGreaterThan(rects[1].area, rects[2].area)
    }

    func testSquarifiedAspectRatiosAreReasonable() {
        let weights = Array(repeating: 1.0, count: 16)
        let square = LayoutRect(x: 0, y: 0, width: 400, height: 400)
        for r in TreemapLayout.squarified(weights: weights, in: square) {
            let aspect = max(r.width / r.height, r.height / r.width)
            XCTAssertLessThan(aspect, 1.5)
        }
    }

    func testZeroAndInvalidWeightsGetEmptyRects() {
        let rects = TreemapLayout.squarified(weights: [10, 0, -5, .nan, 10], in: bounds)
        XCTAssertTrue(rects[1].isEmpty)
        XCTAssertTrue(rects[2].isEmpty)
        XCTAssertTrue(rects[3].isEmpty)
        XCTAssertEqual(rects[0].area + rects[4].area, bounds.area, accuracy: 1e-3)
    }

    func testEmptyInputs() {
        XCTAssertTrue(TreemapLayout.squarified(weights: [], in: bounds).isEmpty)
        let rects = TreemapLayout.squarified(weights: [1, 2], in: LayoutRect(x: 0, y: 0, width: 0, height: 100))
        XCTAssertTrue(rects.allSatisfy(\.isEmpty))
    }

    func testOffsetBounds() {
        let offset = LayoutRect(x: 100, y: 50, width: 300, height: 200)
        let rects = TreemapLayout.squarified(weights: [3, 2, 1], in: offset)
        XCTAssertEqual(rects[0].x, 100, accuracy: 1e-9)
        XCTAssertEqual(rects[0].y, 50, accuracy: 1e-9)
        XCTAssertEqual(rects.reduce(0.0) { $0 + $1.area }, offset.area, accuracy: 1e-6)
    }

    func testHitTesting() {
        let r = LayoutRect(x: 10, y: 10, width: 20, height: 20)
        XCTAssertTrue(r.contains(x: 10, y: 10))
        XCTAssertTrue(r.contains(x: 29.9, y: 29.9))
        XCTAssertFalse(r.contains(x: 30, y: 15))
        XCTAssertFalse(r.contains(x: 5, y: 15))
    }
}

final class FormattingTests: XCTestCase {
    func testSizes() {
        XCTAssertEqual(SizeFormatter.string(0), "0 bytes")
        XCTAssertEqual(SizeFormatter.string(1), "1 byte")
        XCTAssertEqual(SizeFormatter.string(512), "512 bytes")
        XCTAssertEqual(SizeFormatter.string(1_500), "1.50 KB")
        XCTAssertEqual(SizeFormatter.string(45_300_000), "45.3 MB")
        XCTAssertEqual(SizeFormatter.string(123_000_000_000), "123 GB")
        XCTAssertEqual(SizeFormatter.string(2_000_000_000_000), "2.00 TB")
    }

    func testPercents() {
        XCTAssertEqual(SizeFormatter.percent(0), "0%")
        XCTAssertEqual(SizeFormatter.percent(0.0005), "<0.1%")
        XCTAssertEqual(SizeFormatter.percent(0.053), "5.3%")
        XCTAssertEqual(SizeFormatter.percent(0.456), "46%")
        XCTAssertEqual(SizeFormatter.percent(1), "100%")
    }
}
