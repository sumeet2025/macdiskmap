import XCTest
@testable import MacDiskMapKit

final class DuplicateBrowsingTests: XCTestCase {
    private func group(_ id: String, _ names: [String], size: Int64) -> DuplicateGroup {
        DuplicateGroup(id: id, size: size, files: names.map {
            DuplicateFile(path: "/Users/sam/\($0)", size: size, modificationDate: nil)
        })
    }

    private lazy var sample: [DuplicateGroup] = [
        group("a", ["b_movie.mov", "b_movie copy.mov"], size: 500),
        group("b", ["a_photo.jpg", "a_photo 2.jpg", "a_photo 3.jpg"], size: 100),
        group("c", ["c_notes.pdf", "c_notes copy.pdf"], size: 900),
        group("d", ["d_song.mp3", "d_song copy.mp3", "d_song 3.mp3", "d_song 4.mp3"], size: 50),
    ]

    private func ids(_ groups: [DuplicateGroup]) -> [String] { groups.map(\.id) }

    func testSortOrders() {
        XCTAssertEqual(ids(DuplicateSortOrder.wastedSpace.sorted(sample)), ["c", "a", "b", "d"])
        XCTAssertEqual(ids(DuplicateSortOrder.fileSize.sorted(sample)), ["c", "a", "b", "d"])
        XCTAssertEqual(ids(DuplicateSortOrder.copies.sorted(sample)), ["d", "b", "c", "a"])
        XCTAssertEqual(ids(DuplicateSortOrder.name.sorted(sample)), ["b", "a", "c", "d"])
        // pictures (b), videos (a), audio (d), documents (c)
        XCTAssertEqual(ids(DuplicateSortOrder.fileType.sorted(sample)), ["b", "a", "d", "c"])
    }

    func testCategories() {
        XCTAssertEqual(DuplicateFileCategory.of(extension: "HEIC"), .pictures)
        XCTAssertEqual(DuplicateFileCategory.of(extension: "mkv"), .videos)
        XCTAssertEqual(DuplicateFileCategory.of(extension: "flac"), .audio)
        XCTAssertEqual(DuplicateFileCategory.of(extension: "docx"), .documents)
        XCTAssertEqual(DuplicateFileCategory.of(extension: "dmg"), .archives)
        XCTAssertEqual(DuplicateFileCategory.of(extension: "swift"), .other)
        XCTAssertEqual(DuplicateFileCategory.pictures.label(count: 1), "picture")
        XCTAssertEqual(DuplicateFileCategory.pictures.label(count: 64), "pictures")
        XCTAssertEqual(DuplicateFileCategory.videos.label(count: 1), "video")
    }

    func testStatsByCategory() {
        let stats = DuplicateStats.byCategory(sample)
        XCTAssertEqual(stats.map(\.category), [.documents, .videos, .pictures, .audio])
        XCTAssertEqual(stats[0].fileCount, 2)
        XCTAssertEqual(stats[0].wastedBytes, 900)
        XCTAssertEqual(stats[2].fileCount, 3)
        XCTAssertEqual(stats[2].wastedBytes, 200)
        XCTAssertTrue(stats[2].summary.hasPrefix("3 pictures · "), stats[2].summary)
        XCTAssertTrue(DuplicateStats.byCategory([]).isEmpty)
    }

    func testMinimumSizeFilter() {
        XCTAssertEqual(ids(DuplicateStats.filter(sample, minimumSize: 1)), ["a", "b", "c", "d"])
        XCTAssertEqual(ids(DuplicateStats.filter(sample, minimumSize: 100)), ["a", "b", "c"])
        XCTAssertEqual(ids(DuplicateStats.filter(sample, minimumSize: 500)), ["a", "c"])
        XCTAssertTrue(DuplicateStats.filter(sample, minimumSize: 901).isEmpty)
    }

    func testCategoryFilter() {
        XCTAssertEqual(ids(DuplicateStats.filter(sample, category: nil)), ["a", "b", "c", "d"])
        XCTAssertEqual(ids(DuplicateStats.filter(sample, category: .videos)), ["a"])
        XCTAssertEqual(ids(DuplicateStats.filter(sample, category: .pictures)), ["b"])
        XCTAssertEqual(ids(DuplicateStats.filter(sample, category: .audio)), ["d"])
        XCTAssertEqual(ids(DuplicateStats.filter(sample, category: .documents)), ["c"])
        XCTAssertTrue(DuplicateStats.filter(sample, category: .archives).isEmpty)
    }

    func testSelectExtrasInOneGroupOnly() {
        let one = DuplicateFinder.autoSelect([sample[1]], rule: .shortestPath)
        XCTAssertEqual(one.count, 2)
        XCTAssertTrue(one.isSubset(of: Set(sample[1].files.map(\.path))))

        let withoutProtected = DuplicateFinder.autoSelect([sample[3]], rule: .shortestPath) { $0.hasSuffix("d_song 4.mp3") }
        XCTAssertEqual(withoutProtected.count, 2)
        XCTAssertFalse(withoutProtected.contains("/Users/sam/d_song 4.mp3"))

        // Removing the marked copies leaves the other groups ready for the next batch.
        let remaining = sample.compactMap { group -> DuplicateGroup? in
            let files = group.files.filter { !one.contains($0.path) }
            return files.count > 1 ? DuplicateGroup(id: group.id, size: group.size, files: files) : nil
        }
        // Group b had three copies; two were removed, so only one is left and the group is gone.
        XCTAssertEqual(ids(remaining), ["a", "c", "d"])
    }
}
