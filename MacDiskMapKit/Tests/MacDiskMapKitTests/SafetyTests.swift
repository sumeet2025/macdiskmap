import XCTest
@testable import MacDiskMapKit

final class SafetyTests: XCTestCase {
    private let classifier = SafetyClassifier(homeDirectory: "/Users/sam")

    private func level(_ path: String) -> SafetyLevel { classifier.classify(path).level }

    func testSystemFoldersAreProtected() {
        XCTAssertEqual(level("/System"), .protected)
        XCTAssertEqual(level("/System/Library/Caches/com.apple.thing"), .protected) // locked beats deeper rules
        XCTAssertEqual(level("/usr/lib/libz.dylib"), .protected)
        XCTAssertEqual(level("/private/var/vm/sleepimage"), .protected)
        XCTAssertEqual(level("/"), .protected)
    }

    func testCachesAndLogsAreSafe() {
        XCTAssertEqual(level("/Users/sam/Library/Caches"), .safe)
        XCTAssertEqual(level("/Users/sam/Library/Caches/com.example.app/data.db"), .safe)
        XCTAssertEqual(level("/Users/sam/Library/Logs/old.log"), .safe)
        XCTAssertEqual(level("/Library/Caches/x"), .safe)
        XCTAssertEqual(level("/Users/sam/Library/Developer/Xcode/DerivedData/App-abc"), .safe)
    }

    func testDeeperRuleWins() {
        XCTAssertEqual(level("/Users/sam/Library"), .checkFirst)
        XCTAssertEqual(level("/Users/sam/Library/Keychains/login.keychain-db"), .protected)
        XCTAssertEqual(level("/Users/sam/Library/Application Support/Foo"), .checkFirst)
        XCTAssertEqual(level("/Users/sam/Documents/Projects/site/node_modules"), .safe)
        XCTAssertEqual(level("/Users/sam/Documents/Projects/site/node_modules/left-pad/index.js"), .safe)
        XCTAssertEqual(level("/Users/sam/Documents/Projects/site/.git"), .protected)
    }

    func testPersonalFoldersNeedACheck() {
        XCTAssertEqual(level("/Users/sam/Documents/taxes.pdf"), .checkFirst)
        XCTAssertEqual(level("/Users/sam/Downloads/thing.zip"), .checkFirst)
        XCTAssertEqual(level("/Users/sam"), .protected)
        XCTAssertEqual(level("/Users/sam/Pictures/Photos Library.photoslibrary"), .protected)
        XCTAssertEqual(level("/Users/sam/Pictures/Photos Library.photoslibrary/originals/a.heic"), .protected)
    }

    func testNamePatterns() {
        XCTAssertEqual(level("/Users/sam/Downloads/Installer.pkg"), .safe)
        XCTAssertEqual(level("/Users/sam/Downloads/Tool.DMG"), .checkFirst) // case-insensitive
        XCTAssertEqual(level("/Users/sam/Projects/a/.DS_Store"), .safe)
        XCTAssertEqual(level("/Volumes/Backup/Backups.backupdb/Mac/2024"), .protected)
    }

    func testExactAndWildcardPaths() {
        XCTAssertEqual(level("/Applications"), .protected)
        XCTAssertEqual(level("/Applications/Foo.app"), .checkFirst)
        XCTAssertEqual(level("/Volumes/Backup"), .protected)
        XCTAssertEqual(level("/Volumes/Backup/Projects"), .unknown)
    }

    func testUnknownHasAReason() {
        let verdict = classifier.classify("/opt/stuff/file")
        XCTAssertEqual(verdict.level, .unknown)
        XCTAssertNil(verdict.rule)
        XCTAssertFalse(verdict.why.isEmpty)
    }

    func testEveryRuleExplainsItself() {
        for rule in SafetyRuleBook.standard {
            XCTAssertFalse(rule.why.isEmpty, rule.pattern)
            XCTAssertTrue(rule.why.hasSuffix("."), rule.pattern)
        }
    }

    func testDeletionCountsWhatsInside() {
        let library = classifier.classifyForDeletion("/Users/sam/Library")
        XCTAssertEqual(library.level, .protected)
        XCTAssertTrue(library.why.contains("/Users/sam/Library/Keychains"))
        XCTAssertEqual(classifier.classifyForDeletion("/Users").level, .protected)
        XCTAssertEqual(classifier.classifyForDeletion("/Users/sam/Library/Caches").level, .safe)
        XCTAssertEqual(classifier.classifyForDeletion("/Users/sam/Documents").level, .checkFirst)
    }

    func testTrailingSlashAndCache() {
        XCTAssertEqual(level("/Users/sam/Library/Caches/"), .safe)
        XCTAssertEqual(classifier.classify("/Users/sam/Library/Caches"), classifier.classify("/Users/sam/Library/Caches"))
    }

    func testRulesFromJSON() throws {
        let json = """
        [{"pattern": "~/Scratch", "scope": "tree", "level": "safe", "why": "Scratch space."},
         {"pattern": "*.keep", "scope": "name", "level": "protected", "why": "Marked to keep.", "locked": true}]
        """
        let custom = try SafetyClassifier(json: Data(json.utf8), homeDirectory: "/Users/sam")
        XCTAssertEqual(custom.classify("/Users/sam/Scratch/a").level, .safe)
        XCTAssertEqual(custom.classify("/Users/sam/Scratch/b.keep/c").level, .protected)
        XCTAssertEqual(custom.classify("/Users/sam/Other").level, .unknown)
    }

    func testGlob() {
        XCTAssertTrue(SafetyClassifier.glob("*.dmg", "a.dmg"))
        XCTAssertTrue(SafetyClassifier.glob("a?c", "abc"))
        XCTAssertTrue(SafetyClassifier.glob("*", ""))
        XCTAssertTrue(SafetyClassifier.glob("a*b*c", "aXXbYYc"))
        XCTAssertFalse(SafetyClassifier.glob("*.dmg", "a.dmg.part"))
        XCTAssertFalse(SafetyClassifier.glob("a?c", "ac"))
    }

    func testLevelOrdering() {
        XCTAssertEqual([SafetyLevel.protected, .safe, .unknown, .checkFirst].max(), .protected)
        XCTAssertLessThan(SafetyLevel.safe, SafetyLevel.unknown)
    }

    func testClassifyForDeletionIsCaseInsensitive() {
        let library = classifier.classifyForDeletion("/users/SAM/library")
        XCTAssertEqual(library.level, .protected)
        XCTAssertTrue(library.why.contains("/Users/sam/Library/Keychains"))
        XCTAssertEqual(classifier.classifyForDeletion("/USERS").level, .protected)
    }
}
