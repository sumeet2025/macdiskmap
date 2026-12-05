import XCTest
@testable import MacDiskMapKit

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Mount-boundary behaviour: directories on a different device than the scan root are not entered.
final class MountBoundaryTests: XCTestCase {
    private static func options(stay: Bool) -> ScanOptions {
        var o = ScanOptions()
        o.stayOnOneVolume = stay
        return o
    }

    private func device(of path: String) -> UInt64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return POSIX.deviceID(info)
    }

    func testPolicySkipsOnlyOtherDevices() {
        XCTAssertTrue(MountBoundary.isOtherVolume(childDevice: 2, rootDevice: 1, stayOnOneVolume: true))
        XCTAssertFalse(MountBoundary.isOtherVolume(childDevice: 1, rootDevice: 1, stayOnOneVolume: true))
        // Option off: cross into other volumes.
        XCTAssertFalse(MountBoundary.isOtherVolume(childDevice: 2, rootDevice: 1, stayOnOneVolume: false))
    }

    func testMountPointsUnderRootAreSkippedAndNotCounted() async throws {
        let rootPath = "/"
        guard let rootDevice = device(of: rootPath) else { throw XCTSkip("cannot stat /") }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: rootPath)) ?? []
        let otherMounts = names.filter { name in
            let path = "/" + name
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return false }
            return POSIX.deviceID(info) != rootDevice
        }
        guard !otherMounts.isEmpty else { throw XCTSkip("no other mounted volume directly under /") }

        let staying = try await DiskScanner().scan(root: URL(fileURLWithPath: rootPath), options: Self.options(stay: true))
        for name in otherMounts {
            let node = try XCTUnwrap(staying.root.children.first { $0.name == name }, name)
            XCTAssertTrue(node.isSkippedMountPoint, "\(name) is on another device and should be skipped")
            XCTAssertTrue(node.children.isEmpty, "\(name) should not be entered")
        }

        let crossing = try await DiskScanner().scan(root: URL(fileURLWithPath: rootPath), options: Self.options(stay: false))
        for name in otherMounts {
            let node = try XCTUnwrap(crossing.root.children.first { $0.name == name }, name)
            XCTAssertFalse(node.isSkippedMountPoint, "\(name) should be entered when staying on one volume is off")
        }
        // Entering other volumes can only add bytes, never remove them.
        XCTAssertGreaterThanOrEqual(crossing.root.allocatedSize, staying.root.allocatedSize)
    }

    func testScanOfSeparateVolumeDoesNotIncludeRootVolumeChildren() async throws {
        // /proc and /sys are separate filesystems on Linux. Scan one of them as the root and make sure
        // the root itself is scanned, i.e. the boundary is relative to the scan root, not to "/".
        for candidate in ["/proc", "/sys", "/dev"] {
            guard let dev = device(of: candidate), let rootDev = device(of: "/"), dev != rootDev else { continue }
            let result = try await DiskScanner().scan(root: URL(fileURLWithPath: candidate))
            XCTAssertFalse(result.root.isSkippedMountPoint)
            return
        }
        throw XCTSkip("no separate filesystem found")
    }
}

final class DeviceIDConversionTests: XCTestCase {
    func testNegativeSigned32BitDeviceIDDoesNotTrap() {
        let negative: Int32 = -16777200
        XCTAssertEqual(negative.magnitudeBits, UInt64(UInt32(bitPattern: negative)))
        XCTAssertEqual(Int32(-1).magnitudeBits, 0xFFFF_FFFF)
        XCTAssertEqual(Int32(42).magnitudeBits, 42)
        XCTAssertEqual(UInt64(7).magnitudeBits, 7)
    }
}
