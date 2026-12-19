import XCTest
@testable import MacDiskMapKit

final class DuplicateTimingTests: XCTestCase {
    func testElapsedString() {
        XCTAssertEqual(DuplicateTiming.elapsedString(0), "0:00")
        XCTAssertEqual(DuplicateTiming.elapsedString(18.9), "0:18")
        XCTAssertEqual(DuplicateTiming.elapsedString(125), "2:05")
        XCTAssertEqual(DuplicateTiming.elapsedString(3725), "1:02:05")
        XCTAssertEqual(DuplicateTiming.elapsedString(-3), "0:00")
    }

    func testRemainingString() {
        XCTAssertEqual(DuplicateTiming.remainingString(2), "Almost done")
        XCTAssertEqual(DuplicateTiming.remainingString(24), "About 25s left")
        XCTAssertEqual(DuplicateTiming.remainingString(58), "About 1 min left")
        XCTAssertEqual(DuplicateTiming.remainingString(70), "About 1 min left")
        XCTAssertEqual(DuplicateTiming.remainingString(200), "About 3 min left")
        XCTAssertEqual(DuplicateTiming.remainingString(7200), "About 2 hr left")
    }

    func testEstimateWaitsForEnoughProgress() {
        let start = Date(timeIntervalSince1970: 1_000)
        var p = DuplicateProgress(phase: .fullHash, done: 1, total: 1000, bytesDone: 1_000, bytesTotal: 1_000_000_000, phaseStartedAt: start)
        XCTAssertNil(p.estimatedSecondsLeft(at: start.addingTimeInterval(2)))
        XCTAssertNil(p.estimatedSecondsLeft(at: start.addingTimeInterval(10)), "too little done yet")

        p.bytesDone = 250_000_000
        p.done = 250
        let left = p.estimatedSecondsLeft(at: start.addingTimeInterval(10))
        XCTAssertEqual(left ?? -1, 30, accuracy: 0.001)

        let grouping = DuplicateProgress(phase: .grouping, done: 0, total: 0, phaseStartedAt: start)
        XCTAssertNil(grouping.estimatedSecondsLeft(at: start.addingTimeInterval(60)))
    }

    func testFractionUsesBytes() {
        let p = DuplicateProgress(phase: .partialHash, done: 50, total: 100, bytesDone: 10, bytesTotal: 40)
        XCTAssertEqual(p.fraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(DuplicateProgress(phase: .partialHash, done: 50, total: 100).fraction, 0.5, accuracy: 0.0001)
    }

    func testProgressReportsBytesAndPhaseStart() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("duptiming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let big = Data((0..<300_000).map { UInt8($0 % 251) })
        for name in ["a.bin", "b.bin", "c.bin"] {
            try big.write(to: base.appendingPathComponent(name))
        }
        let root = try await DiskScanner().scan(root: base).root
        var seen: [DuplicateProgress] = []
        _ = DuplicateFinder(minimumSize: 1, exclusions: .none).find(in: root, progress: { seen.append($0) })
        XCTAssertTrue(seen.contains { $0.phase == .partialHash && $0.bytesTotal > 0 })
        let last = try XCTUnwrap(seen.last)
        XCTAssertEqual(last.phase, .fullHash)
        XCTAssertEqual(last.bytesTotal, 900_000)
        XCTAssertEqual(last.bytesDone, last.bytesTotal)
        XCTAssertEqual(last.fraction, 1)
        XCTAssertNotNil(last.phaseStartedAt)
    }
}
