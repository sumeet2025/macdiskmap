import XCTest
@testable import MacDiskMapKit

/// Clock the tests can move forward.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
    func advance(days: Double) { now = now.addingTimeInterval(days * 86_400) }
}

final class VaultTests: XCTestCase {
    var base: URL!
    var home: URL!
    var external: URL!
    var clock: TestClock!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        home = base.appendingPathComponent("home")
        external = base.appendingPathComponent("Volumes/Backup")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    /// Everything under `external` is "another volume"; everything else is the home volume.
    func makeLocator() -> VaultLocator {
        let externalPath = external.standardizedFileURL.path
        let basePath = base.standardizedFileURL.path
        return VaultLocator(homeDirectory: home.path) { path in
            if path == externalPath || path.hasPrefix(externalPath + "/") { return 2 }
            if path == basePath || path.hasPrefix(basePath + "/") || path == "/" || basePath.hasPrefix(path + "/") { return 1 }
            return 1
        }
    }

    func makeVault() -> Vault {
        let clock = self.clock!
        return Vault(locator: makeLocator(), registryURL: base.appendingPathComponent("support/vaults.json"),
                     volumesDirectory: base.appendingPathComponent("Volumes").path,
                     now: { clock.now })
    }

    @discardableResult
    func write(_ url: URL, _ text: String = "hello") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: Locating

    func testHomeVolumeUsesHomeVault() {
        let locator = makeLocator()
        let file = home.appendingPathComponent("Documents/a.txt").path
        try? write(URL(fileURLWithPath: file))
        let location = locator.location(for: file)
        XCTAssertEqual(location?.vaultRoot, home.standardizedFileURL.path + "/.MacDiskMapVault")
        XCTAssertEqual(location?.volumeRoot, "/")
    }

    func testOtherVolumeUsesVaultAtItsMountPoint() throws {
        let file = try write(external.appendingPathComponent("Photos/2024/a.jpg"))
        let location = makeLocator().location(for: file.path)
        XCTAssertEqual(location?.vaultRoot, external.standardizedFileURL.path + "/.MacDiskMapVault")
        XCTAssertEqual(location?.volumeRoot, external.standardizedFileURL.path)
    }

    func testVolumeRootItselfHasNoVault() {
        XCTAssertNil(makeLocator().location(for: external.path))
        XCTAssertNil(makeLocator().location(for: "/"))
    }

    // MARK: Moving in and restoring

    func testMoveToVaultRenamesAndRecords() throws {
        let vault = makeVault()
        let file = try write(home.appendingPathComponent("Downloads/big.zip"), "zipzipzip")
        let batch = UUID()
        let item = try vault.moveToVault(file, size: 1234, batch: batch)
        XCTAssertFalse(exists(file))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.storedPath))
        XCTAssertEqual(item.size, 1234)
        XCTAssertEqual(item.batchID, batch)
        XCTAssertEqual(item.originalPath, file.standardizedFileURL.path)
        XCTAssertEqual(item.deletedAt, clock.now)
        XCTAssertFalse(item.isDirectory)
        XCTAssertEqual(vault.items().map(\.id), [item.id])
        XCTAssertEqual(vault.totalSize(), 1234)
    }

    func testManifestSurvivesANewVaultInstance() throws {
        let file = try write(external.appendingPathComponent("a.txt"))
        let item = try makeVault().moveToVault(file, batch: UUID())
        let reopened = makeVault()
        XCTAssertEqual(reopened.items().map(\.id), [item.id], "the external vault is found through the registry")
        XCTAssertEqual(reopened.items().first?.originalPath, file.standardizedFileURL.path)
    }

    func testSizeIsMeasuredWhenNotGiven() throws {
        let folder = home.appendingPathComponent("Project")
        try write(folder.appendingPathComponent("a.bin"), String(repeating: "x", count: 10_000))
        try write(folder.appendingPathComponent("sub/b.bin"), String(repeating: "y", count: 10_000))
        let item = try makeVault().moveToVault(folder, batch: UUID())
        XCTAssertTrue(item.isDirectory)
        XCTAssertGreaterThanOrEqual(item.size, 20_000)
    }

    func testRestorePutsItBack() throws {
        let vault = makeVault()
        let file = try write(home.appendingPathComponent("Desktop/note.txt"), "keep me")
        let item = try vault.moveToVault(file, batch: UUID())
        let restored = try vault.restore(item)
        XCTAssertEqual(restored.standardizedFileURL.path, file.standardizedFileURL.path)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "keep me")
        XCTAssertTrue(vault.items().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.containerPath))
    }

    func testRestoreRecreatesMissingParentFolders() throws {
        let vault = makeVault()
        let file = try write(home.appendingPathComponent("Work/2025/Q1/report.pdf"))
        let item = try vault.moveToVault(file, batch: UUID())
        try FileManager.default.removeItem(at: home.appendingPathComponent("Work"))
        try vault.restore(item)
        XCTAssertTrue(exists(file))
    }

    func testRestoreOntoATakenNameNeedsKeepBoth() throws {
        let vault = makeVault()
        let file = try write(home.appendingPathComponent("a.txt"), "old")
        let item = try vault.moveToVault(file, batch: UUID())
        try write(file, "new")
        XCTAssertTrue(vault.originalPathIsTaken(item))
        XCTAssertThrowsError(try vault.restore(item)) { error in
            XCTAssertEqual(error as? VaultError, .originalExists(file.standardizedFileURL.path))
        }
        let restored = try vault.restore(item, onConflict: .keepBoth)
        XCTAssertEqual(restored.lastPathComponent, "a (restored).txt")
        XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }

    func testRestoreBatchBringsBackEverythingFromOneDelete() throws {
        let vault = makeVault()
        let batch = UUID()
        let a = try write(home.appendingPathComponent("a.txt"))
        let b = try write(external.appendingPathComponent("b.txt"))
        let c = try write(home.appendingPathComponent("c.txt"))
        try vault.moveToVault(a, batch: batch)
        try vault.moveToVault(b, batch: batch)
        try vault.moveToVault(c, batch: UUID())
        let results = vault.restore(batch: batch)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { (try? $0.result.get()) != nil })
        XCTAssertTrue(exists(a))
        XCTAssertTrue(exists(b))
        XCTAssertFalse(exists(c))
        XCTAssertEqual(vault.items().count, 1)
    }

    func testRefusesToVaultTheVault() throws {
        let vault = makeVault()
        let file = try write(home.appendingPathComponent("a.txt"))
        let item = try vault.moveToVault(file, batch: UUID())
        XCTAssertThrowsError(try vault.moveToVault(URL(fileURLWithPath: item.storedPath), batch: UUID())) { error in
            XCTAssertEqual(error as? VaultError, .alreadyInVault(item.storedPath))
        }
    }

    func testMissingFileIsReported() {
        XCTAssertThrowsError(try makeVault().moveToVault(home.appendingPathComponent("nope"), batch: UUID()))
    }

    // MARK: Purging

    func testPurgeExpiredRespectsRetention() throws {
        let vault = makeVault()
        let old = try vault.moveToVault(try write(home.appendingPathComponent("old.txt")), batch: UUID())
        clock.advance(days: 5)
        let recent = try vault.moveToVault(try write(home.appendingPathComponent("recent.txt")), batch: UUID())
        clock.advance(days: 2.5) // old: 7.5 days, recent: 2.5 days
        XCTAssertEqual(vault.purgeExpired(retention: .never), [])
        XCTAssertEqual(vault.purgeExpired(retention: .fourteenDays), [])
        let purged = vault.purgeExpired(retention: .sevenDays)
        XCTAssertEqual(purged.map(\.id), [old.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.containerPath))
        XCTAssertEqual(vault.items().map(\.id), [recent.id])
        XCTAssertEqual(vault.purgeExpired(retention: .oneDay).map(\.id), [recent.id])
    }

    func testEmptyRemovesEverythingOnEveryVolume() throws {
        let vault = makeVault()
        try vault.moveToVault(try write(home.appendingPathComponent("a.txt")), batch: UUID())
        try vault.moveToVault(try write(external.appendingPathComponent("b.txt")), batch: UUID())
        XCTAssertEqual(vault.empty().count, 2)
        XCTAssertTrue(vault.items().isEmpty)
    }

    func testEntriesWhoseFilesVanishedAreDropped() throws {
        let vault = makeVault()
        let item = try vault.moveToVault(try write(home.appendingPathComponent("a.txt")), batch: UUID())
        try FileManager.default.removeItem(atPath: item.containerPath)
        XCTAssertTrue(vault.items().isEmpty)
    }

    func testDaysLeft() {
        let item = VaultItem(batchID: UUID(), originalPath: "/a", volumeRelativePath: "a",
                             deletedAt: clock.now, size: 1, isDirectory: false, vaultRoot: "/v")
        XCTAssertEqual(item.daysLeft(.sevenDays, now: clock.now), 7)
        XCTAssertEqual(item.daysLeft(.sevenDays, now: clock.now.addingTimeInterval(6.2 * 86_400)), 1)
        XCTAssertEqual(item.daysLeft(.sevenDays, now: clock.now.addingTimeInterval(8 * 86_400)), 0)
        XCTAssertNil(item.daysLeft(.never, now: clock.now))
    }

    func testRestoredNames() {
        XCTAssertEqual(Vault.restoredName("a.txt") { _ in false }, "a (restored).txt")
        XCTAssertEqual(Vault.restoredName("a.txt") { $0 == "a (restored).txt" }, "a (restored 2).txt")
        XCTAssertEqual(Vault.restoredName(".DS_Store") { _ in false }, ".DS_Store (restored)")
        XCTAssertEqual(Vault.restoredName("Folder") { _ in false }, "Folder (restored)")
    }

    // MARK: Deleting through the engine

    func testDeletionEngineMovesIntoTheVault() throws {
        let vault = makeVault()
        let root = home.appendingPathComponent("Scan")
        try write(root.appendingPathComponent("x/one.txt"))
        try write(root.appendingPathComponent("two.txt"))
        let batch = UUID()
        let remover = LocalRemoval.remover(mode: .vault, vault: vault, batch: batch,
                                           sizes: [root.appendingPathComponent("two.txt").standardizedFileURL.path: 99])
        let endpoint = LocalTransferEndpoint(root: root, trash: remover)
        func entry(_ rel: String, kind: ItemKind) -> TransferEntry {
            let url = endpoint.url(forRelativePath: rel)
            return TransferEntry(relativePath: rel, name: url.lastPathComponent,
                                 side: CompareSide(url: url, kind: kind, logicalSize: 5, allocatedSize: 5, modificationDate: nil, isReadable: true))
        }
        let plan = DeletionPlan(items: [DeletionItem(entry: entry("x", kind: .directory), isPhone: false),
                                        DeletionItem(entry: entry("two.txt", kind: .file), isPhone: false)])
        let report = DeletionEngine(endpoint: endpoint).run(plan: plan)
        XCTAssertTrue(report.succeeded, "\(report.failures)")
        XCTAssertEqual(report.removed, 2)
        XCTAssertFalse(exists(root.appendingPathComponent("x")))
        XCTAssertFalse(exists(root.appendingPathComponent("two.txt")))
        let items = vault.items(inBatch: batch)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first { $0.name == "two.txt" }?.size, 99)
    }

    func testPermanentRemoverDeletes() throws {
        let file = try write(home.appendingPathComponent("gone.txt"))
        try LocalRemoval.remover(mode: .permanent, vault: nil, batch: UUID())(file)
        XCTAssertFalse(exists(file))
    }

    // MARK: Corrupt manifest & external volume discovery

    func testCorruptManifestIsBackedUpAndNotOverwrittenOnMove() throws {
        let vault = makeVault()
        let first = try write(home.appendingPathComponent("first.txt"), "one")
        _ = try vault.moveToVault(first, batch: UUID())

        let manifestURL = URL(fileURLWithPath: vault.locator.homeVaultRoot).appendingPathComponent("manifest.json")
        let corruptBytes = Data("{ not valid json".utf8)
        try corruptBytes.write(to: manifestURL)

        let second = try write(home.appendingPathComponent("second.txt"), "two")
        XCTAssertThrowsError(try vault.moveToVault(second, batch: UUID())) { error in
            guard case VaultError.manifest = error else {
                return XCTFail("Expected VaultError.manifest, got \(error)")
            }
        }
        // Original second file is still in place, corrupt manifest is untouched and backed up.
        XCTAssertTrue(exists(second))
        XCTAssertEqual(try Data(contentsOf: manifestURL), corruptBytes)
        let backupURL = URL(fileURLWithPath: vault.locator.homeVaultRoot).appendingPathComponent("manifest.corrupt.json")
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptBytes)

        // itemsWithErrors surfaces the error and does not spam extra backups.
        let loaded = vault.itemsWithErrors()
        XCTAssertTrue(loaded.items.isEmpty)
        XCTAssertEqual(loaded.errors.count, 1)
        // The message names the real manifest and backup, not the literal "(path)".
        XCTAssertTrue(loaded.errors[0].contains(manifestURL.path), loaded.errors[0])
        XCTAssertTrue(loaded.errors[0].contains("manifest.corrupt.json"), loaded.errors[0])
        XCTAssertFalse(loaded.errors[0].contains("(path)"), loaded.errors[0])
        let backupFiles = try FileManager.default.contentsOfDirectory(atPath: vault.locator.homeVaultRoot)
            .filter { $0.hasPrefix("manifest.corrupt") }
        XCTAssertEqual(backupFiles.count, 1)
    }

    func testDiscoversRemountedExternalVolumeUnderNewName() throws {
        let vault = makeVault()
        let file = try write(external.appendingPathComponent("Photos/pic.jpg"), "pixels")
        let item = try vault.moveToVault(file, batch: UUID())

        // Simulate the volume remounting as /Volumes/Backup 1 (not in vaults.json).
        let remounted = base.appendingPathComponent("Volumes/Backup 1")
        try FileManager.default.moveItem(at: external, to: remounted)

        let fresh = makeVault()
        let discovered = fresh.items()
        XCTAssertEqual(discovered.map(\.id), [item.id])
        XCTAssertEqual(discovered.first?.originalPath, remounted.appendingPathComponent("Photos/pic.jpg").standardizedFileURL.path)
        XCTAssertEqual(discovered.first?.vaultRoot, remounted.appendingPathComponent(".MacDiskMapVault").standardizedFileURL.path)
    }
}
