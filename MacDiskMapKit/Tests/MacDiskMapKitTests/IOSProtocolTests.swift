import XCTest
@testable import MacDiskMapKit
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

final class IOSProtocolTests: XCTestCase {
    // MARK: Codecs

    func testUSBMuxFramingRoundTrip() throws {
        let data = try USBMux.encode(["MessageType": "ListDevices"], tag: 42)
        let header = try USBMux.decodeHeader(data)
        XCTAssertEqual(header.length, UInt32(data.count))
        XCTAssertEqual(header.version, 1)
        XCTAssertEqual(header.messageType, 8)
        XCTAssertEqual(header.tag, 42)
        XCTAssertEqual(Array(data.prefix(4)), [UInt8(data.count & 0xFF), UInt8((data.count >> 8) & 0xFF), 0, 0])
        let body = try Plist.decodeDictionary(data.dropFirst(16))
        XCTAssertEqual(Plist.string(body["MessageType"]), "ListDevices")
    }

    func testPortIsSentInNetworkByteOrder() {
        XCTAssertEqual(USBMux.wirePort(62078), 0x7EF2) // 62078 = 0xF27E
        XCTAssertEqual(USBMux.wirePort(49152), 0x00C0)
    }

    func testLockdownFramingIsBigEndianLength() throws {
        let frame = try PlistStreamConnection.frame(["Request": "QueryType"])
        let length = Int(frame.readBE(UInt32.self, at: 0))
        XCTAssertEqual(length, frame.count - 4)
        XCTAssertEqual(frame[0], 0)
    }

    func testPairRecordParsing() throws {
        let device = FakeIOSDevice()
        let record = try PairRecord.parse(device.pairRecordData)
        XCTAssertEqual(record.hostID, "HOST-1234")
        XCTAssertNil(record.systemBUID)
        XCTAssertNotNil(PEM.der(from: record.hostCertificate))
        XCTAssertThrowsError(try PairRecord.parse(Plist.encode(["HostID": "x"]))) { error in
            XCTAssertEqual(error as? IOSDeviceError, .noPairRecord)
        }
    }

    func testLockdownErrorMapping() {
        XCTAssertEqual(LockdownClient.error(for: "PasswordProtected"), .locked)
        XCTAssertEqual(LockdownClient.error(for: "PairingDialogResponsePending"), .pairingPending)
        XCTAssertEqual(LockdownClient.error(for: "UserDeniedPairing"), .pairingDenied)
        XCTAssertEqual(LockdownClient.error(for: "InvalidHostID"), .invalidHostID)
        XCTAssertEqual(LockdownClient.error(for: "SomethingElse"), .lockdown("SomethingElse"))
        XCTAssertTrue(IOSDeviceError.noPairRecord.needsTrust)
        XCTAssertFalse(IOSDeviceError.locked.needsTrust)
        XCTAssertTrue(IOSDeviceError.tls("x").allowsToolFallback)
        XCTAssertFalse(IOSDeviceError.locked.allowsToolFallback)
    }

    func testAFCPacketRoundTrip() throws {
        var parameters = Data("/DCIM".utf8); parameters.append(0)
        let packet = AFCPacket(operation: AFC.Operation.readDirectory.rawValue, packetNumber: 3, parameters: parameters,
                               payload: Data([1, 2, 3]))
        let data = packet.encode()
        XCTAssertEqual(String(decoding: data.prefix(8), as: UTF8.self), "CFA6LPAA")
        let header = try AFCPacket.decodeHeader(data)
        XCTAssertEqual(header.entireLength, UInt64(40 + 6 + 3))
        XCTAssertEqual(header.thisLength, UInt64(40 + 6))
        XCTAssertEqual(header.packetNumber, 3)
        XCTAssertEqual(header.operation, 3)
        let device = FakeIOSDevice()
        let stream = FakeStream(device: device)
        // Feed the packet back through a stream reader.
        let reader = BufferStream(data)
        XCTAssertEqual(try AFCPacket.read(from: reader), packet)
        _ = stream
    }

    func testAFCFileInfoParsing() {
        var data = Data()
        for s in ["st_size", "1234", "st_blocks", "8", "st_ifmt", "S_IFREG", "st_mtime", "1700000000500000000"] {
            data.append(Data(s.utf8)); data.append(0)
        }
        let info = AFCFileInfo.parse(data)
        XCTAssertEqual(info.size, 1234)
        XCTAssertEqual(info.allocatedBytes, 4096)
        XCTAssertEqual(info.kind, .file)
        XCTAssertEqual(info.modified?.timeIntervalSince1970 ?? 0, 1_700_000_000.5, accuracy: 0.001)
        XCTAssertEqual(AFCPacket.strings(Data(".\0..\0DCIM\0".utf8)), [".", "..", "DCIM"])
    }

    func testDiskUsageAndStorageReport() {
        let usage = IOSDiskUsage.parse(
            usage: ["TotalDiskCapacity": 128_000_000_000 as Int64, "TotalSystemCapacity": 10_000_000_000 as Int64,
                    "TotalDataCapacity": 118_000_000_000 as Int64, "AmountDataAvailable": 28_000_000_000 as Int64,
                    "PhotoUsage": 20_000_000_000 as Int64, "CameraUsage": 0, "DeviceName": "ignored"],
            factory: ["TotalDiskCapacity": 1, "MobileApplicationUsage": 5_000_000_000 as Int64])
        XCTAssertEqual(usage.totalDiskCapacity, 128_000_000_000)
        XCTAssertEqual(usage.freeBytes, 28_000_000_000)
        XCTAssertEqual(usage.usedBytes, 100_000_000_000)
        XCTAssertNil(usage.values["DeviceName"])

        let apps = [
            IOSApp(bundleID: "com.a", name: "A", kind: .user, staticBytes: 3_000_000_000, dynamicBytes: 7_000_000_000),
            IOSApp(bundleID: "com.apple.mobilesafari", name: "Safari", kind: .system, staticBytes: 500_000_000, dynamicBytes: 1_000_000_000),
        ]
        let report = IOSStorageReport.build(usage: usage, apps: apps, cameraRollBytes: nil)
        let byKind = Dictionary(uniqueKeysWithValues: report.categories.map { ($0.kind, $0.bytes) })
        XCTAssertEqual(byKind[.apps], 3_000_000_000) // system app bundles excluded
        XCTAssertEqual(byKind[.appData], 8_000_000_000)
        XCTAssertEqual(byKind[.photos], 20_000_000_000)
        XCTAssertEqual(byKind[.system], 10_000_000_000)
        XCTAssertEqual(byKind[.other], 100_000_000_000 - 41_000_000_000)
        XCTAssertEqual(report.categoriesTotal, 100_000_000_000)

        // Without app sizes or photo usage: MobileApplicationUsage and the Camera Roll scan stand in.
        let bare = IOSDiskUsage.parse(usage: ["TotalDiskCapacity": 64_000_000_000 as Int64, "TotalDataAvailable": 4_000_000_000 as Int64],
                                      factory: ["MobileApplicationUsage": 5_000_000_000 as Int64])
        let report2 = IOSStorageReport.build(usage: bare, apps: nil, cameraRollBytes: 9_000_000_000)
        XCTAssertEqual(report2.categories.map(\.kind), [.apps, .photos, .other])
        XCTAssertEqual(report2.categories.last?.bytes, 60_000_000_000 - 14_000_000_000)
        XCTAssertFalse(report2.notes.isEmpty)
    }

    func testInstallationProxyParsing() throws {
        let request = InstallationProxy.browseRequest()
        XCTAssertEqual(Plist.string(request["Command"]), "Browse")
        let options = Plist.dict(request["ClientOptions"])
        XCTAssertEqual(Plist.string(options?["ApplicationType"]), "Any")
        XCTAssertTrue((options?["ReturnAttributes"] as? [String])?.contains("DynamicDiskUsage") ?? false)

        let (apps, done) = try InstallationProxy.parseResponse([
            "Status": "BrowsingApplications",
            "CurrentList": [
                ["CFBundleIdentifier": "net.whatsapp.WhatsApp", "CFBundleDisplayName": "WhatsApp", "ApplicationType": "User",
                 "StaticDiskUsage": 300_000_000 as Int64, "DynamicDiskUsage": 9_000_000_000 as Int64],
                ["CFBundleIdentifier": "com.apple.Maps", "CFBundleName": "Maps", "ApplicationType": "System"],
                ["CFBundleDisplayName": "No ID"],
            ],
        ])
        XCTAssertFalse(done)
        XCTAssertEqual(apps.count, 2)
        XCTAssertEqual(apps[0].name, "WhatsApp")
        XCTAssertEqual(apps[0].kind, .user)
        XCTAssertEqual(apps[0].totalBytes, 9_300_000_000)
        XCTAssertEqual(apps[1].name, "Maps")
        XCTAssertEqual(apps[1].kind, .system)
        XCTAssertTrue(try InstallationProxy.parseResponse(["Status": "Complete"]).done)
        XCTAssertThrowsError(try InstallationProxy.parseResponse(["Error": "APIInternalError", "ErrorDescription": "boom"]))
    }

    // MARK: End to end against a fake device

    func testOverviewOverFakeDevice() throws {
        let device = FakeIOSDevice()
        let devices = try device.service().listDevices()
        XCTAssertEqual(devices, [USBMuxDevice(deviceID: 7, udid: device.udid, connectionType: "USB", productID: 4776)])

        let overview = try device.service().readOverview(udid: device.udid)
        XCTAssertEqual(overview.name, "Sumeet's iPhone")
        XCTAssertEqual(overview.productType, "iPhone15,2")
        XCTAssertEqual(overview.productVersion, "26.1")
        XCTAssertEqual(overview.usage.totalDiskCapacity, 256_000_000_000)
        XCTAssertEqual(overview.usage.usedBytes, 156_000_000_000)
        XCTAssertEqual(overview.usage.mobileApplicationUsage, 30_000_000_000)
        XCTAssertEqual(Plist.string(device.startSessionFields["HostID"]), device.hostID)
        XCTAssertEqual(Plist.string(device.startSessionFields["SystemBUID"]), device.buid)
        XCTAssertTrue(device.log.contains("mux:ReadBUID"))
        XCTAssertEqual(device.log.filter { $0.hasPrefix("tls:") }.count, 1)
    }

    func testAppsOverFakeDevice() throws {
        let device = FakeIOSDevice()
        device.apps = [
            ["CFBundleIdentifier": "com.small", "CFBundleDisplayName": "Small", "ApplicationType": "User",
             "StaticDiskUsage": 10, "DynamicDiskUsage": 5],
            ["CFBundleIdentifier": "com.big", "CFBundleDisplayName": "Big", "ApplicationType": "User",
             "StaticDiskUsage": 1000, "DynamicDiskUsage": 5000],
            ["CFBundleIdentifier": "com.apple.Music", "CFBundleDisplayName": "Music", "ApplicationType": "System",
             "StaticDiskUsage": 100, "DynamicDiskUsage": 0],
        ]
        let apps = try device.service().readApps(udid: device.udid)
        XCTAssertEqual(apps.map(\.bundleID), ["com.big", "com.apple.Music", "com.small"])
        XCTAssertTrue(device.log.contains("lockdown:StartService"))
        XCTAssertTrue(device.log.contains("instproxy:Browse"))
        XCTAssertTrue((device.browseOptions["ReturnAttributes"] as? [String])?.contains("StaticDiskUsage") ?? false)
    }

    func testCameraRollScanOverFakeDevice() throws {
        let device = FakeIOSDevice()
        device.addSampleCameraRoll()
        var updates = 0
        let rootURL = IOSLocation.url(deviceKey: device.udid, name: "Camera Roll")
        let result = try device.service().scanCameraRoll(udid: device.udid, rootURL: rootURL, progress: { _ in updates += 1 })
        let root = result.root
        XCTAssertFalse(root.url.isFileURL)
        XCTAssertEqual(root.url.scheme, "macdiskmap-ios")
        XCTAssertEqual(root.name, "Camera Roll")
        XCTAssertEqual(root.logicalSize, 52_001_000)
        XCTAssertEqual(root.allocatedSize, (3912 + 97_660 + 8) * 512)
        XCTAssertEqual(root.fileCount, 3)
        XCTAssertEqual(result.progress.unreadableItems, 1)
        XCTAssertEqual(result.unreadablePaths.count, 1)
        XCTAssertGreaterThan(updates, 0)
        let movie = root.node(atRelativePath: "100APPLE/IMG_0002.MOV")
        XCTAssertEqual(movie?.logicalSize, 50_000_000)
        XCTAssertNotNil(movie?.modificationDate)
        // Only read operations were sent.
        let operations = Set(device.log.filter { $0.hasPrefix("afc:") }.map { $0.split(separator: ":")[1] })
        XCTAssertEqual(operations, ["3", "10"])
    }

    func testCameraRollScanCancels() {
        let device = FakeIOSDevice()
        device.addSampleCameraRoll()
        XCTAssertThrowsError(try device.service().scanCameraRoll(
            udid: device.udid, rootURL: IOSLocation.url(deviceKey: device.udid, name: "Camera Roll"),
            isCancelled: { true })) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testMissingDCIMIsExplained() {
        let device = FakeIOSDevice()
        XCTAssertThrowsError(try device.service().scanCameraRoll(udid: device.udid, rootURL: IOSLocation.url(deviceKey: "x", name: "y"))) { error in
            guard case .protocolError(let message) = error as? IOSDeviceError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("DCIM"))
        }
    }

    func testServiceSSLUsesTLSForTheServiceToo() throws {
        let device = FakeIOSDevice()
        device.addSampleCameraRoll()
        device.afcUsesSSL = true
        device.includeBUIDInRecord = true
        _ = try device.service().scanCameraRoll(udid: device.udid, rootURL: IOSLocation.url(deviceKey: "x", name: "y"))
        XCTAssertEqual(device.log.filter { $0.hasPrefix("tls:") }.count, 2)
        XCTAssertFalse(device.log.contains("mux:ReadBUID"))
    }

    func testTrustAndLockStates() {
        let untrusted = FakeIOSDevice()
        untrusted.hasPairRecord = false
        XCTAssertThrowsError(try untrusted.service().readOverview(udid: untrusted.udid)) {
            XCTAssertEqual($0 as? IOSDeviceError, .noPairRecord)
        }

        let locked = FakeIOSDevice()
        locked.startSessionError = "PasswordProtected"
        XCTAssertThrowsError(try locked.service().readOverview(udid: locked.udid)) {
            XCTAssertEqual($0 as? IOSDeviceError, .locked)
        }

        let pending = FakeIOSDevice()
        pending.startSessionError = "PairingDialogResponsePending"
        XCTAssertThrowsError(try pending.service().readApps(udid: pending.udid)) {
            XCTAssertEqual($0 as? IOSDeviceError, .pairingPending)
        }

        let lockedService = FakeIOSDevice()
        lockedService.startServiceError = "PasswordProtected"
        XCTAssertThrowsError(try lockedService.service().readApps(udid: lockedService.udid)) {
            XCTAssertEqual($0 as? IOSDeviceError, .locked)
        }

        let device = FakeIOSDevice()
        XCTAssertThrowsError(try device.service().readOverview(udid: "someone-else")) {
            XCTAssertEqual($0 as? IOSDeviceError, .notConnected)
        }
        XCTAssertThrowsError(try device.service(tls: nil).readOverview(udid: device.udid)) {
            XCTAssertEqual($0 as? IOSDeviceError, .tlsUnavailable)
        }
    }

    func testReaderRethrowsWhenNoToolsInstalled() {
        let device = FakeIOSDevice()
        XCTAssertThrowsError(try IOSDeviceReader.overview(udid: device.udid, service: device.service(tls: nil), tools: nil)) {
            XCTAssertEqual($0.iosDeviceError, .tlsUnavailable)
            XCTAssertEqual(($0 as? IOSStepError)?.step, "lockdown StartSession")
        }
        XCTAssertEqual(try IOSDeviceReader.overview(udid: device.udid, service: device.service(), tools: nil).1, "USB")
    }

    func testWatcherReportsAttachAndDetach() {
        let device = FakeIOSDevice()
        let got = expectation(description: "events")
        got.expectedFulfillmentCount = 2
        let events = EventBox()
        let watcher = USBMuxWatcher(socketPath: "/fake", open: { _ in FakeStream(device: device) }) { event in
            events.append(event)
            got.fulfill()
        }
        watcher.start()
        wait(for: [got], timeout: 5)
        watcher.stop()
        XCTAssertEqual(events.all, [.attached(USBMuxDevice(deviceID: 7, udid: device.udid, connectionType: "USB", productID: 4776)),
                                    .detached(deviceID: 7)])
    }

    // MARK: libimobiledevice fallback parsing

    func testToolOutputParsing() throws {
        let general = try Plist.encode(["DeviceName": "iPad", "DeviceClass": "iPad", "ProductVersion": "27.0"])
        let usage = try Plist.encode(["TotalDiskCapacity": 64_000_000_000 as Int64, "AmountDataAvailable": 1_000_000_000 as Int64])
        let overview = try IMobileDeviceTools.parseOverview(general: general, usage: usage, factory: nil)
        XCTAssertEqual(overview.name, "iPad")
        XCTAssertEqual(overview.usage.usedBytes, 63_000_000_000)

        let list: [Any] = [
            ["CFBundleIdentifier": "com.x", "CFBundleDisplayName": "X", "ApplicationType": "User", "StaticDiskUsage": 1, "DynamicDiskUsage": 2],
        ]
        var output = Data("Total: 1 apps\n".utf8)
        output.append(try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0))
        let apps = try IMobileDeviceTools.parseAppList(output)
        XCTAssertEqual(apps.map(\.bundleID), ["com.x"])

        XCTAssertEqual(IMobileDeviceTools.error(from: "ERROR: Could not connect to lockdownd: Password protected (-17)", tool: "ideviceinfo"), .locked)
        XCTAssertEqual(IMobileDeviceTools.error(from: "ERROR: No device found!", tool: "ideviceinfo"), .notConnected)
        XCTAssertEqual(IMobileDeviceTools.error(from: "Pairing dialog response pending", tool: "ideviceinfo"), .pairingPending)
    }

    // MARK: A real Unix socket

    func testUSBMuxOverRealUnixSocket() throws {
        let path = NSTemporaryDirectory() + "mdm-usbmuxd-\(UUID().uuidString.prefix(8))"
        let server = try UnixServer(path: path)
        defer { server.stop(); unlink(path) }
        let device = FakeIOSDevice()
        server.serveOnce { stream in
            // Bridge the real socket to the fake usbmuxd.
            let fake = FakeStream(device: device)
            let header = try stream.read(exactly: 16)
            let length = Int(try USBMux.decodeHeader(header).length)
            try fake.write(header + stream.read(exactly: length - 16))
            let replyHeader = try fake.read(exactly: 16)
            let replyLength = Int(try USBMux.decodeHeader(replyHeader).length)
            try stream.write(replyHeader + fake.read(exactly: replyLength - 16))
        }
        let service = IOSDeviceService(socketPath: path, tls: nil)
        let devices = try service.listDevices()
        XCTAssertEqual(devices.first?.udid, device.udid)
        XCTAssertThrowsError(try POSIXSocketStream.connectUnix(path: path + "-missing")) {
            guard case .usbmuxUnavailable = $0 as? IOSDeviceError else { return XCTFail("\($0)") }
        }
    }
}

final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [USBMuxEvent] = []
    func append(_ event: USBMuxEvent) { lock.lock(); events.append(event); lock.unlock() }
    var all: [USBMuxEvent] { lock.lock(); defer { lock.unlock() }; return events }
}

/// Reads from a fixed buffer.
final class BufferStream: ByteStream {
    var data: Data
    var readTimeout: TimeInterval?
    init(_ data: Data) { self.data = data }
    func write(_ data: Data) throws {}
    func read(exactly count: Int) throws -> Data {
        guard data.count >= count else { throw IOSDeviceError.connectionClosed }
        defer { data.removeFirst(count) }
        return Data(data.prefix(count))
    }
    func close() {}
}

/// A one-connection Unix socket server on a background thread.
final class UnixServer: @unchecked Sendable {
    let fd: Int32
    private var thread: Thread?

    init(path: String) throws {
        #if canImport(Darwin)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 1) == 0 else { throw IOSDeviceError.usbmuxUnavailable("bind failed") }
    }

    func serveOnce(_ handler: @escaping @Sendable (POSIXSocketStream) throws -> Void) {
        let fd = self.fd
        let thread = Thread {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            let stream = POSIXSocketStream(fd: client, readTimeout: 5)
            try? handler(stream)
            stream.close()
        }
        self.thread = thread
        thread.start()
    }

    func stop() {
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #else
        _ = Glibc.close(fd)
        #endif
    }
}
