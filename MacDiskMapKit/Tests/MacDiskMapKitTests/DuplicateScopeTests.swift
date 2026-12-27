import XCTest
@testable import MacDiskMapKit

final class DuplicateScopeTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("dupscope-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    private func write(_ relative: String, seed: UInt8, size: Int = 200_000) throws -> URL {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
        return url
    }

    private func scan() async throws -> FileNode {
        try await DiskScanner().scan(root: base).root
    }

    private func names(_ report: DuplicateReport) -> Set<String> {
        Set(report.groups.flatMap { $0.files.map(\.name) })
    }

    func testDefaultMinimumSizeIs100KB() async throws {
        try write("small/a.txt", seed: 1, size: 50_000)
        try write("small/b.txt", seed: 1, size: 50_000)
        try write("big/a.bin", seed: 2)
        try write("big/b.bin", seed: 2)
        let root = try await scan()
        XCTAssertEqual(DuplicateFinder().minimumSize, 100 * 1024)
        XCTAssertEqual(names(DuplicateFinder().find(in: root)), ["a.bin", "b.bin"])
        XCTAssertEqual(DuplicateFinder(minimumSize: 1).find(in: root).groups.count, 2)
    }

    func testDefaultExclusionsSkipDeveloperCachesAndBundles() async throws {
        for folder in ["node_modules", ".git", "DerivedData", "Caches", "Proj.xcodeproj", "Photos Library.photoslibrary", "Tool.app"] {
            try write("\(folder)/a.dat", seed: 3)
            try write("\(folder)/sub/b.dat", seed: 3)
        }
        try write("docs/a.dat", seed: 4)
        try write("docs/b.dat", seed: 4)
        let root = try await scan()
        let report = DuplicateFinder().find(in: root)
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(Set(report.groups[0].files.map(\.folder)), [base.appendingPathComponent("docs").path])

        let all = DuplicateFinder(exclusions: .none).find(in: root)
        XCTAssertEqual(all.groups.count, 2)
    }

    func testEachExclusionCanBeTurnedOff() async throws {
        try write("node_modules/a.dat", seed: 5)
        try write("node_modules/b.dat", seed: 5)
        try write("Tool.app/Contents/a.dat", seed: 6)
        try write("Tool.app/Contents/b.dat", seed: 6)
        let root = try await scan()
        XCTAssertTrue(DuplicateFinder().find(in: root).groups.isEmpty)

        var keepDev = DuplicateExclusions()
        keepDev.developerAndCaches = false
        XCTAssertEqual(names(DuplicateFinder(exclusions: keepDev).find(in: root)), ["a.dat", "b.dat"])

        var keepApps = DuplicateExclusions()
        keepApps.appBundles = false
        XCTAssertEqual(DuplicateFinder(exclusions: keepApps).find(in: root).groups.count, 1)
        XCTAssertTrue(DuplicateFinder(exclusions: keepApps).find(in: root).groups[0].files.allSatisfy { $0.path.contains("Tool.app") })
    }

    func testSystemPathsAndProtectedPredicate() async throws {
        let home = "/Users/someone"
        XCTAssertTrue(DuplicateFinder.isSystemPath("/System/Library/Fonts", home: home))
        XCTAssertTrue(DuplicateFinder.isSystemPath("/usr/lib", home: home))
        XCTAssertTrue(DuplicateFinder.isSystemPath("/Library/Application Support", home: home))
        XCTAssertTrue(DuplicateFinder.isSystemPath("/private/var/db", home: home))
        XCTAssertTrue(DuplicateFinder.isSystemPath("/Applications", home: home))
        // Drives and folders under /Volumes are not system paths, so an external drive is searched normally.
        XCTAssertFalse(DuplicateFinder.isSystemPath("/Volumes", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/Volumes/Backup", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/Volumes/Backup/Projects", home: home))
        XCTAssertTrue(DuplicateFinder.isVolumesFolder("/Volumes"))
        XCTAssertTrue(DuplicateFinder.isVolumesFolder("/System/Volumes/Data/Volumes"))
        XCTAssertFalse(DuplicateFinder.isVolumesFolder("/Volumes/Backup"))
        XCTAssertTrue(DuplicateFinder.isSystemPath("/Users/someone/Library/Preferences", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/Users", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/Users/someone/Documents", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/System", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/System/Volumes/Data", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/System/Volumes/Data/Users/someone", home: home))
        XCTAssertTrue(DuplicateFinder.isSystemPath("/System/Volumes/Data/Library", home: home))
        XCTAssertFalse(DuplicateFinder.isSystemPath("/VolumesX/file", home: home))

        // A protected folder chosen as the search root is still searched.
        try write("node_modules/a.dat", seed: 7)
        try write("node_modules/b.dat", seed: 7)
        let root = try await scan()
        let nodeModules = try XCTUnwrap(root.node(withID: base.appendingPathComponent("node_modules").path))
        XCTAssertEqual(DuplicateFinder().find(in: nodeModules).groups.count, 1)

        try write("secret/a.dat", seed: 8)
        try write("secret/b.dat", seed: 8)
        let root2 = try await scan()
        let withoutProtected = DuplicateFinder().find(in: root2, isProtected: { $0.hasSuffix("/secret") })
        XCTAssertTrue(withoutProtected.groups.isEmpty)
        var off = DuplicateExclusions()
        off.systemAndProtected = false
        XCTAssertEqual(DuplicateFinder(exclusions: off).find(in: root2, isProtected: { $0.hasSuffix("/secret") }).groups.count, 1)
    }

    // MARK: External drives under /Volumes

    /// Writes a file at an absolute path, creating its folder.
    @discardableResult
    private func writeAbsolute(_ path: String, seed: UInt8, size: Int = 200_000) throws -> URL {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
        return url
    }

    /// A temporary folder whose path is under /Volumes.
    /// On Linux, /Volumes itself is writable. On a Mac it is owned by root, so the
    /// folder is created inside a mounted drive under /Volumes instead.
    private func makeVolumesFolder() throws -> URL {
        let fm = FileManager.default
        let name = "mdm-dupscope-\(UUID().uuidString)"
        let direct = URL(fileURLWithPath: "/Volumes/\(name)")
        if fm.isWritableFile(atPath: "/Volumes") {
            try fm.createDirectory(at: direct, withIntermediateDirectories: true)
            return direct
        }
        let entries = (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? []
        for entry in entries.sorted() {
            let candidate = "/Volumes/\(entry)"
            if (try? fm.destinationOfSymbolicLink(atPath: candidate)) != nil { continue }
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: candidate, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard fm.isWritableFile(atPath: candidate) else { continue }
            let url = URL(fileURLWithPath: candidate).appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        throw XCTSkip("No writable folder under /Volumes")
    }

    /// A folder node that isn't on disk, used to stand in for "/" or "/Volumes".
    private func directory(_ path: String, children: [FileNode]) -> FileNode {
        let node = FileNode(url: URL(fileURLWithPath: path, isDirectory: true), name: (path as NSString).lastPathComponent,
                            kind: .directory, deviceID: 1, inode: 1)
        for child in children { node.append(child: child) }
        return node
    }

    private func paths(_ report: DuplicateReport) -> Set<String> {
        Set(report.groups.flatMap { $0.files.map(\.path) })
    }

    func testDuplicatesInFolderOnExternalVolumeAreFoundWithDefaultExclusions() async throws {
        let volume = try makeVolumesFolder()
        defer { try? FileManager.default.removeItem(at: volume) }
        // Same layout as the reported case: one copy at the top, one in a subfolder.
        let folder = volume.appendingPathComponent("Temp Foder to test MacDiskMap")
        let a = try writeAbsolute(folder.appendingPathComponent("D1 B block.png").path, seed: 20)
        let b = try writeAbsolute(folder.appendingPathComponent("TestFolder/D1 B block2.png").path, seed: 20)
        try writeAbsolute(folder.appendingPathComponent("TestFolder/only-once.png").path, seed: 21)

        let scannedFolder = try await DiskScanner().scan(root: folder).root
        let report = DuplicateFinder().find(in: scannedFolder)
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(paths(report), [a.path, b.path])

        // Searching the whole drive finds them too.
        let scannedVolume = try await DiskScanner().scan(root: volume).root
        XCTAssertEqual(paths(DuplicateFinder().find(in: scannedVolume)), [a.path, b.path])

        // Other exclusions still apply on an external drive.
        try writeAbsolute(folder.appendingPathComponent("node_modules/x.dat").path, seed: 22)
        try writeAbsolute(folder.appendingPathComponent("node_modules/y.dat").path, seed: 22)
        let rescanned = try await DiskScanner().scan(root: folder).root
        XCTAssertEqual(DuplicateFinder().find(in: rescanned).groups.count, 1)
    }

    func testVolumesFolderBelowStartupDiskRootIsStillSkipped() async throws {
        let volume = try makeVolumesFolder()
        defer { try? FileManager.default.removeItem(at: volume) }
        // Two identical files on another drive, inside /Volumes/<drive>.
        try writeAbsolute(volume.appendingPathComponent("a.bin").path, seed: 23)
        try writeAbsolute(volume.appendingPathComponent("sub/b.bin").path, seed: 23)
        let drive = try await DiskScanner().scan(root: volume).root
        let volumesNode = directory("/Volumes", children: [drive])

        // Startup-disk style: "/" with /Volumes below it, plus an internal folder with its own pair.
        try write("docs/a.dat", seed: 24)
        try write("docs/b.dat", seed: 24)
        let internalRoot = try await scan()
        let startup = directory("/", children: [volumesNode] + internalRoot.children)
        let report = DuplicateFinder().find(in: startup)
        XCTAssertEqual(report.groups.count, 1, "other drives under /Volumes stay out of a startup-disk search")
        XCTAssertEqual(names(report), ["a.dat", "b.dat"])

        // The same holds for the Data volume's twin of /Volumes.
        let twin = directory("/System/Volumes/Data/Volumes", children: [drive])
        let viaData = directory("/System/Volumes/Data", children: [twin])
        XCTAssertTrue(DuplicateFinder().find(in: viaData).groups.isEmpty)

        // With "System and protected folders" off, /Volumes is searched, as before.
        var off = DuplicateExclusions()
        off.systemAndProtected = false
        XCTAssertEqual(DuplicateFinder(exclusions: off).find(in: viaData).groups.count, 1)

        // /Volumes chosen as the search root is searched, like any folder the user picks.
        XCTAssertEqual(DuplicateFinder().find(in: volumesNode).groups.count, 1)
    }

    func testInternalDiskDuplicatesStillFoundWithDefaultExclusions() async throws {
        try write("D1 B block.png", seed: 25)
        try write("TestFolder/D1 B block2.png", seed: 25)
        let root = try await scan()
        let report = DuplicateFinder().find(in: root)
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(names(report), ["D1 B block.png", "D1 B block2.png"])
    }

    func testSearchesSeveralFoldersOnce() async throws {
        try write("one/a.dat", seed: 9)
        try write("two/a.dat", seed: 9)
        try write("three/a.dat", seed: 9)
        try write("one/inner/a.dat", seed: 9)
        let root = try await scan()
        let one = try XCTUnwrap(root.node(withID: base.appendingPathComponent("one").path))
        let two = try XCTUnwrap(root.node(withID: base.appendingPathComponent("two").path))
        let inner = try XCTUnwrap(root.node(withID: base.appendingPathComponent("one/inner").path))

        let report = DuplicateFinder().find(in: [one, two, one, inner])
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(report.groups[0].files.count, 3, "one, one/inner and two; three is outside, and nothing is counted twice")
        XCTAssertEqual(DuplicateFinder().find(in: [FileNode]()).groups.count, 0)
    }

    func testPhotosFilterAppliesBeforeHashing() async throws {
        try write("x/IMG_1.jpg", seed: 10)
        try write("y/IMG_1.jpg", seed: 10)
        try write("x/doc.pdf", seed: 11)
        try write("y/doc.pdf", seed: 11)
        let root = try await scan()
        let media = DuplicateFinder(filter: .photosAndVideos).find(in: root)
        XCTAssertEqual(media.groups.count, 1)
        XCTAssertEqual(media.filesChecked, 2, "documents aren't grouped or hashed")
        XCTAssertEqual(DuplicateFinder().find(in: root).filesChecked, 4)
    }

    func testParallelHashingMatchesSingleWorker() async throws {
        for i in 0..<40 {
            let seed = UInt8(i % 7)
            try write("f\(i % 5)/file\(i).bin", seed: seed, size: 150_000 + (i % 3) * 40_000)
            try write("g/small\(i).txt", seed: seed, size: 2_000 + i % 4)
        }
        let root = try await scan()
        func summary(_ report: DuplicateReport) -> [String] {
            report.groups.map { $0.id + ":" + $0.files.map(\.path).joined(separator: "|") }
        }
        let single = DuplicateFinder(minimumSize: 1, workerCount: 1).find(in: root)
        let parallel = DuplicateFinder(minimumSize: 1, workerCount: 8).find(in: root)
        XCTAssertGreaterThan(single.groups.count, 3)
        XCTAssertEqual(summary(single), summary(parallel))
        XCTAssertEqual(single.filesChecked, parallel.filesChecked)
        let waste = parallel.groups.map(\.wastedBytes)
        XCTAssertEqual(waste, waste.sorted(by: >))
    }

    func testParallelCancellation() async throws {
        for i in 0..<60 { try write("c/file\(i).bin", seed: 12, size: 300_000) }
        let root = try await scan()
        let flag = LockedFlag()
        let report = DuplicateFinder(workerCount: 4).find(in: root, progress: { progress in
            if progress.phase == .fullHash && progress.done > 0 { flag.set() }
        }, isCancelled: { flag.isSet })
        XCTAssertTrue(report.cancelled)
        XCTAssertTrue(report.groups.isEmpty)
    }

    func testProgressNeverGoesBackwards() async throws {
        for i in 0..<50 { try write("p/file\(i).bin", seed: UInt8(i % 3), size: 250_000) }
        let root = try await scan()
        let seen = ProgressLog()
        _ = DuplicateFinder(workerCount: 4).find(in: root, progress: { seen.add($0) })
        let full = seen.values.filter { $0.phase == .fullHash }
        XCTAssertEqual(full.map(\.done), full.map(\.done).sorted())
        XCTAssertEqual(full.last?.fraction, 1)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DuplicateProgress] = []
    var values: [DuplicateProgress] { lock.lock(); defer { lock.unlock() }; return stored }
    func add(_ p: DuplicateProgress) { lock.lock(); stored.append(p); lock.unlock() }
}
