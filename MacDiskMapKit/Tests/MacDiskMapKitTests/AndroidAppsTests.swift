import XCTest
@testable import MacDiskMapKit

enum DiskStatsFixtures {
    /// Stock Android 13 (Pixel-style), org.json array formatting.
    static let stock = """
    Latency: 2ms [512B Data Write]
    Recent Disk Write Speed (kB/s) = 95831
    Data-Free: 85899348K / 115084476K total = 74% free
    Cache-Free: 85899348K / 115084476K total = 74% free
    System-Free: 0K / 5233148K total = 0% free
    Metadata-Free: 57928K / 60400K total = 95% free
    File-based Encryption: true
    App Size: 6442450944
    App Data Size: 4294967296
    App Cache Size: 536870912
    Photos Size: 2147483648
    Videos Size: 1073741824
    Audio Size: 10485760
    Downloads Size: 524288000
    System Size: 12884901888
    Other Size: 314572800
    Package Names: ["com.google.android.youtube","com.whatsapp","android","com.google.android.gms"]
    App Sizes: [301989888,104857600,52428800,734003200]
    App Data Sizes: [209715200,3221225472,1048576,524288000]
    Cache Sizes: [104857600,52428800,0,262144000]

    """

    /// MIUI 12.5 (Android 11) style: CRLF line endings, a "Cache-Error" line, write speed unavailable,
    /// spaces in the arrays, escaped slashes, and WhatsApp listed twice (main and Dual apps user).
    static let miui = [
        "Latency: 11ms [512B Data Write]",
        "Recent Disk Write Speed data unavailable",
        "Data-Free: 24117248K / 109051904K total = 22% free",
        "Cache-Error: java.lang.IllegalArgumentException: Invalid path: /cache",
        "System-Free: 0K / 4194304K total = 0% free",
        "File-based Encryption: true",
        "App Size: 1250",
        "App Data Size: 1675",
        "App Cache Size: 160",
        "Photos Size: 9000",
        "Videos Size: 8000",
        "Audio Size: 70",
        "Downloads Size: 600",
        "System Size: 15032385536",
        "Other Size: 500",
        "Package Names: [\"com.whatsapp\", \"com.miui.gallery\", \"com.whatsapp\", \"com.mi.android.globallauncher\", \"org.example\\/odd\"]",
        "App Sizes: [100, 50, 100, 1000, 0]",
        "App Data Sizes: [1000, 20, 500, 150, 5]",
        "Cache Sizes: [100, 5, 50, 5, -1]",
        "",
    ].joined(separator: "\r\n")

    /// The daily job hasn't run yet: only the live half.
    static let noCache = """
    Latency: 3ms [512B Data Write]
    Data-Free: 12345678K / 111222333K total = 11% free
    System-Free: 0K / 3170140K total = 0% free
    File-based Encryption: true

    """

    static let mismatched = """
    App Size: 10
    Package Names: ["a","b","c"]
    App Sizes: [1,2,3]
    App Data Sizes: [1,2]
    Cache Sizes: [0,0,0]
    """

    static let denied = "Permission Denial: can't dump diskstats from from pid=1234, uid=10123 due to missing android.permission.DUMP permission\n"
}

final class DiskStatsTests: XCTestCase {
    func testStockOutput() {
        let stats = DiskStats.parse(DiskStatsFixtures.stock)
        XCTAssertEqual(stats.freeSpace["Data"], DiskStats.FreeSpace(freeBytes: 85899348 * 1024, totalBytes: 115084476 * 1024))
        XCTAssertEqual(stats.freeSpace["Metadata"]?.totalBytes, 60400 * 1024)
        XCTAssertEqual(stats.appSize, 6442450944)
        XCTAssertEqual(stats.appCacheSize, 536870912)
        XCTAssertEqual(stats.systemSize, 12884901888)
        XCTAssertEqual(stats.otherSize, 314572800)
        XCTAssertEqual(stats.apps.count, 4)
        XCTAssertEqual(stats.apps[1], DiskStats.AppEntry(packageName: "com.whatsapp", appBytes: 104857600,
                                                          dataBytes: 3221225472, cacheBytes: 52428800))
        XCTAssertNil(stats.appListProblem)
        XCTAssertTrue(stats.hasCachedSizes)
    }

    func testMIUIOutput() {
        let stats = DiskStats.parse(DiskStatsFixtures.miui)
        XCTAssertEqual(stats.freeSpace["Data"]?.usedBytes, (109051904 - 24117248) * 1024)
        XCTAssertNil(stats.freeSpace["Cache"], "the error line is skipped")
        XCTAssertEqual(stats.systemSize, 15032385536)
        // WhatsApp's two users are merged: code counted once, data and cache added.
        XCTAssertEqual(stats.apps.map(\.packageName), ["com.whatsapp", "com.miui.gallery", "com.mi.android.globallauncher", "org.example/odd"])
        XCTAssertEqual(stats.apps[0], DiskStats.AppEntry(packageName: "com.whatsapp", appBytes: 100, dataBytes: 1500, cacheBytes: 150))
        XCTAssertEqual(stats.apps[3].cacheBytes, 0, "negative sizes are clamped")
    }

    func testNoCachedSizes() {
        let stats = DiskStats.parse(DiskStatsFixtures.noCache)
        XCTAssertFalse(stats.hasCachedSizes)
        XCTAssertTrue(stats.apps.isEmpty)
        XCTAssertNotNil(stats.appListProblem)
        XCTAssertEqual(stats.freeSpace["Data"]?.freeBytes, 12345678 * 1024)
    }

    func testMismatchedArraysAreDiscarded() {
        let stats = DiskStats.parse(DiskStatsFixtures.mismatched)
        XCTAssertTrue(stats.apps.isEmpty)
        XCTAssertNotNil(stats.appListProblem)
        XCTAssertEqual(stats.appSize, 10)
    }

    func testArrayParsing() {
        XCTAssertEqual(DiskStats.parseNumberArray("[]"), [])
        XCTAssertEqual(DiskStats.parseNumberArray("[1, -2,3]"), [1, -2, 3])
        XCTAssertNil(DiskStats.parseNumberArray("[1,x]"))
        XCTAssertNil(DiskStats.parseNumberArray("1,2"))
        XCTAssertEqual(DiskStats.parseStringArray("[\"a\",\"b.c\"]"), ["a", "b.c"])
        XCTAssertNil(DiskStats.parseFreeSpace("garbage"))
    }

    func testPackageLists() {
        let plain = "package:com.whatsapp\npackage:com.miui.gallery\r\n\nWARNING: linker: something\n"
        XCTAssertEqual(PackageList.parse(plain), ["com.whatsapp", "com.miui.gallery"])
        let withPaths = """
        package:/data/app/~~Zk3g==/com.whatsapp-AbC==/base.apk=com.whatsapp
        package:/system/priv-app/MiuiGallery/MiuiGallery.apk=com.miui.gallery
        package:/product/app/Chrome/Chrome.apk=com.android.chrome uid:10120
        """
        XCTAssertEqual(PackageList.parse(withPaths), ["com.whatsapp", "com.miui.gallery", "com.android.chrome"])
    }

    func testAppNames() {
        XCTAssertEqual(AppNames.displayName(for: "com.whatsapp"), "WhatsApp")
        XCTAssertEqual(AppNames.displayName(for: "com.example.weatherapp.android"), "Weatherapp")
        XCTAssertEqual(AppNames.displayName(for: "org.videolan.vlc"), "Vlc")
        XCTAssertEqual(AppNames.displayName(for: "x"), "X")
    }
}

final class AndroidAppsReportTests: XCTestCase {
    func testCategoriesExplainUsedSpaceWithScan() {
        let stats = DiskStats.parse(DiskStatsFixtures.miui)
        let context = PhoneStorageContext(usedBytes: 30_000, totalBytes: 100_000, scannedFilesBytes: 20_000)
        let report = AndroidAppsReport.build(diskStats: stats, userPackages: ["com.whatsapp"],
                                             systemPackages: ["com.miui.gallery", "com.mi.android.globallauncher"],
                                             context: context, model: "Redmi Note 9S", androidVersion: "11")
        func bytes(_ kind: StorageCategory.Kind) -> Int64? { report.categories.first { $0.kind == kind }?.bytes }
        XCTAssertEqual(bytes(.apps), 1250)
        XCTAssertEqual(bytes(.appData), 1675 - 160)
        XCTAssertEqual(bytes(.cache), 160)
        XCTAssertEqual(bytes(.media), 20_000, "the File Transfer scan wins over Android's estimate")
        XCTAssertEqual(bytes(.other), 30_000 - 1250 - 1675 - 20_000)
        XCTAssertEqual(bytes(.system), 15032385536)
        XCTAssertEqual(report.sharedStorageUsed, 30_000)
        // Shared storage categories add up to the used space; System is on top, as Settings counts it.
        XCTAssertEqual(report.categoriesTotal - 15032385536, 30_000)

        XCTAssertEqual(report.apps.first?.packageName, "com.whatsapp")
        let whatsapp = report.apps[0]
        XCTAssertEqual(whatsapp.kind, .user)
        XCTAssertEqual(whatsapp.name, "WhatsApp")
        XCTAssertEqual(whatsapp.appBytes, 100)
        XCTAssertEqual(whatsapp.dataBytes, 1350, "data excludes cache")
        XCTAssertEqual(whatsapp.cacheBytes, 150)
        XCTAssertEqual(whatsapp.totalBytes, 1600)
        XCTAssertEqual(report.apps.first { $0.packageName == "com.miui.gallery" }?.kind, .system)
        XCTAssertNil(report.apps.first { $0.packageName == "org.example/odd" },
                     "diskstats still lists it, but pm doesn't: uninstalled since Android last measured")
        XCTAssertEqual(report.userAppCount, 1)
        XCTAssertEqual(report.systemAppCount, 2)
        XCTAssertEqual(report.apps.map(\.totalBytes), report.apps.map(\.totalBytes).sorted(by: >))
    }

    func testWithoutScanUsesAndroidMediaFiguresAndDataPartition() {
        let stats = DiskStats.parse(DiskStatsFixtures.stock)
        let report = AndroidAppsReport.build(diskStats: stats, userPackages: [], systemPackages: [], context: PhoneStorageContext())
        let media = report.categories.first { $0.kind == .media }?.bytes
        XCTAssertEqual(media, 2147483648 + 1073741824 + 10485760 + 524288000 + 314572800)
        XCTAssertEqual(report.sharedStorageUsed, (115084476 - 85899348) * 1024)
        XCTAssertTrue(report.notes.contains { $0.contains("Scan the phone") } == false)
    }

    func testNoCachedSizesStillExplainsWhatItCan() {
        let stats = DiskStats.parse(DiskStatsFixtures.noCache)
        let report = AndroidAppsReport.build(diskStats: stats, userPackages: ["a"], systemPackages: ["b"],
                                             context: PhoneStorageContext(usedBytes: 1000, totalBytes: 5000, scannedFilesBytes: 400))
        XCTAssertTrue(report.apps.isEmpty)
        XCTAssertEqual(report.categories.map(\.kind), [.media, .other])
        XCTAssertEqual(report.categories.last?.bytes, 600)
        XCTAssertFalse(report.notes.isEmpty)
    }

    func testUninstalledAppsAreDroppedOncePmHasAnswered() {
        var stats = DiskStats()
        stats.apps = [
            DiskStats.AppEntry(packageName: "com.google.android.apps.youtube.music", appBytes: 500, dataBytes: 300, cacheBytes: 0),
            DiskStats.AppEntry(packageName: "com.whatsapp", appBytes: 100, dataBytes: 50, cacheBytes: 0),
            DiskStats.AppEntry(packageName: "com.miui.gallery", appBytes: 10, dataBytes: 5, cacheBytes: 0),
        ]
        let after = AndroidAppsReport.build(diskStats: stats, userPackages: ["com.whatsapp"], systemPackages: ["com.miui.gallery"],
                                            context: PhoneStorageContext())
        XCTAssertEqual(after.apps.map(\.packageName), ["com.whatsapp", "com.miui.gallery"])
        // If pm didn't answer, nothing can be told apart, so everything stays.
        let unknown = AndroidAppsReport.build(diskStats: stats, userPackages: [], systemPackages: [], context: PhoneStorageContext())
        XCTAssertEqual(unknown.apps.count, 3)
    }

    func testOvercountingIsNoted() {
        let stats = DiskStats.parse(DiskStatsFixtures.miui)
        let report = AndroidAppsReport.build(diskStats: stats, userPackages: [], systemPackages: [],
                                             context: PhoneStorageContext(usedBytes: 10_000, totalBytes: 50_000, scannedFilesBytes: 20_000))
        XCTAssertNil(report.categories.first { $0.kind == .other })
        XCTAssertTrue(report.notes.contains { $0.contains("counted twice") })
    }
}

/// Answers shell commands from a table.
final class FakeShell: ADBShell {
    var responses: [String: String]
    private(set) var commands: [String] = []
    init(_ responses: [String: String]) { self.responses = responses }
    func shell(_ command: String, timeout: TimeInterval) throws -> String {
        commands.append(command)
        guard let response = responses[command] else { throw ADBError.commandFailed(command) }
        return response
    }
}

final class AndroidAppsLoaderTests: XCTestCase {
    func testLoadsOverAShell() throws {
        let shell = FakeShell([
            "dumpsys diskstats": DiskStatsFixtures.miui,
            "pm list packages -3": "package:com.whatsapp\n",
            "pm list packages -s": "package:com.miui.gallery\npackage:com.mi.android.globallauncher\n",
            "getprop ro.product.model; getprop ro.build.version.release": "Redmi Note 9S\n11\n",
        ])
        let report = try AndroidAppsLoader.load(shell: shell, context: PhoneStorageContext(usedBytes: 81_843_000_000, totalBytes: 111_000_000_000))
        XCTAssertEqual(report.model, "Redmi Note 9S")
        XCTAssertEqual(report.androidVersion, "11")
        XCTAssertEqual(report.apps.count, 3, "the package pm no longer lists is left out")
        XCTAssertTrue(shell.commands.allSatisfy { $0.hasPrefix("dumpsys") || $0.hasPrefix("pm list") || $0.hasPrefix("getprop") },
                      "only read-only commands")
    }

    func testMissingPackageListsDontFailTheLoad() throws {
        let shell = FakeShell(["dumpsys diskstats": DiskStatsFixtures.stock])
        let report = try AndroidAppsLoader.load(shell: shell, context: PhoneStorageContext())
        XCTAssertEqual(report.apps.count, 4)
        XCTAssertTrue(report.apps.allSatisfy { $0.kind == .unknown })
        XCTAssertNil(report.model)
    }

    func testPermissionDenial() {
        let shell = FakeShell(["dumpsys diskstats": DiskStatsFixtures.denied])
        XCTAssertThrowsError(try AndroidAppsLoader.load(shell: shell, context: PhoneStorageContext())) { error in
            guard case .commandFailed? = error as? ADBError else { return XCTFail("\(error)") }
        }
    }

    func testEndToEndOverFakeADBD() throws {
        let adbd = FakeADBD()
        adbd.outputs = [
            "dumpsys diskstats": [String(DiskStatsFixtures.stock.prefix(300)), String(DiskStatsFixtures.stock.dropFirst(300))],
            "pm list packages -3": ["package:com.whatsapp\n"],
            "pm list packages -s": ["package:android\n", "package:com.google.android.gms\n"],
            "getprop ro.product.model; getprop ro.build.version.release": ["Pixel 8\n14\n"],
        ]
        let device = ADBDevice(transport: adbd)
        try device.connect(signer: FakeSigner())
        let report = try AndroidAppsLoader.load(shell: device, context: PhoneStorageContext())
        XCTAssertEqual(report.apps.count, 3, "the fixture's fourth package isn't in either pm list")
        XCTAssertEqual(report.apps.first { $0.packageName == "com.whatsapp" }?.kind, .user)
        XCTAssertEqual(report.apps.first { $0.packageName == "android" }?.kind, .system)
        XCTAssertEqual(report.model, "Pixel 8")
    }
}

final class ADBCommandLineTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("adb-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes a stand-in `adb` script.
    private func fakeADB(_ body: String) throws -> URL {
        let url = directory.appendingPathComponent("adb")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testRunsShellWithSerial() throws {
        let adb = try fakeADB(#"echo "args: $*""#)
        let output = try ADBCommandLine(executable: adb, serial: "abc123").shell("dumpsys diskstats", timeout: 10)
        XCTAssertEqual(output, "args: -s abc123 shell dumpsys diskstats\n")
    }

    func testLargeOutputDoesNotStall() throws {
        let adb = try fakeADB("i=0; while [ $i -lt 20000 ]; do echo 'package:com.example.app'; i=$((i+1)); done")
        let output = try ADBCommandLine(executable: adb, serial: nil).shell("pm list packages", timeout: 30)
        XCTAssertEqual(PackageList.parse(output).count, 20000)
    }

    func testUnauthorizedAndMissingDevice() throws {
        let unauthorized = try fakeADB("echo 'error: device unauthorized.' >&2; exit 1")
        XCTAssertThrowsError(try ADBCommandLine(executable: unauthorized, serial: "x").shell("ls", timeout: 10)) { error in
            XCTAssertEqual(error as? ADBError, .unauthorized)
        }
        let missing = try fakeADB("echo \"error: device 'x' not found\" >&2; exit 1")
        XCTAssertThrowsError(try ADBCommandLine(executable: missing, serial: "x").shell("ls", timeout: 10)) { error in
            guard case .adbTool? = error as? ADBError else { return XCTFail("\(error)") }
        }
    }

    func testTimeout() throws {
        let slow = try fakeADB("sleep 5")
        XCTAssertThrowsError(try ADBCommandLine(executable: slow, serial: nil).shell("ls", timeout: 0.5)) { error in
            XCTAssertEqual(error as? ADBError, .timeout)
        }
    }

    func testLocate() throws {
        _ = try fakeADB("true")
        let sdk = directory.deletingLastPathComponent().appendingPathComponent("sdk-\(UUID().uuidString)")
        let tools = sdk.appendingPathComponent("platform-tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sdk) }
        try FileManager.default.copyItem(at: directory.appendingPathComponent("adb"), to: tools.appendingPathComponent("adb"))
        let found = ADBCommandLine.locate(environment: ["ANDROID_HOME": sdk.path, "PATH": directory.path], home: "/nonexistent")
        XCTAssertEqual(found?.path, tools.appendingPathComponent("adb").path)
        XCTAssertEqual(ADBCommandLine.locate(environment: ["PATH": directory.path], home: "/nonexistent")?.path,
                       directory.appendingPathComponent("adb").path)
        XCTAssertTrue(ADBCommandLine.candidatePaths(environment: [:], home: "/Users/me").contains("/Users/me/Library/Android/sdk/platform-tools/adb"))
    }
}
