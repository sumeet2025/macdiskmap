import Foundation
@testable import MacDiskMapKit

/// An in-memory usbmuxd + lockdownd + installation_proxy + AFC, enough to drive IOSDeviceService.
final class FakeIOSDevice: @unchecked Sendable {
    enum Entry {
        case directory
        case file(size: Int64, blocks: Int64, mtimeNanos: UInt64)
        case unreadableDirectory
    }

    let udid = "00008030-001A2C3E0C38802E"
    let deviceID = 7
    let hostID = "HOST-1234"
    let buid = "BUID-5678"
    let installationPort: UInt16 = 49152
    let afcPort: UInt16 = 49153

    var hasPairRecord = true
    var includeBUIDInRecord = false
    var startSessionError: String?
    var startServiceError: String?
    var afcUsesSSL = false
    var deviceName = "Sumeet's iPhone"
    var files: [String: Entry] = [:]
    var apps: [[String: Any]] = []
    /// How many disk_usage GetValue requests lockdownd answers by hanging up.
    var diskUsageDrops = 0

    private let lock = NSLock()
    private(set) var log: [String] = []
    private(set) var startSessionFields: [String: Any] = [:]
    private(set) var browseOptions: [String: Any] = [:]

    /// True if this request should be dropped (and counts it).
    func takeDiskUsageDrop() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard diskUsageDrops > 0 else { return false }
        diskUsageDrops -= 1
        return true
    }

    func record(_ entry: String) {
        lock.lock(); log.append(entry); lock.unlock()
    }

    var pairRecordData: Data {
        var record: [String: Any] = [
            "HostID": hostID,
            "HostCertificate": Data("-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n".utf8),
            "HostPrivateKey": Data("-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----\n".utf8),
            "RootCertificate": Data("root".utf8),
            "DeviceCertificate": Data("device".utf8),
        ]
        if includeBUIDInRecord { record["SystemBUID"] = buid }
        return try! Plist.encode(record)
    }

    func service(tls: IOSTLSUpgrader? = FakeIOSDevice.passthroughTLS) -> IOSDeviceService {
        IOSDeviceService(socketPath: "/fake/usbmuxd", tls: tls, open: { [self] _, _ in FakeStream(device: self) })
    }

    static let passthroughTLS: IOSTLSUpgrader = { stream, record in
        (stream as? FakeStream)?.device.record("tls:\(record.hostID)")
        return stream
    }

    fileprivate func setStartSession(_ fields: [String: Any]) {
        lock.lock(); startSessionFields = fields; lock.unlock()
    }

    fileprivate func setBrowse(_ options: [String: Any]) {
        lock.lock(); browseOptions = options; lock.unlock()
    }

    /// A small Camera Roll.
    func addSampleCameraRoll() {
        files = [
            "/DCIM": .directory,
            "/DCIM/100APPLE": .directory,
            "/DCIM/100APPLE/IMG_0001.HEIC": .file(size: 2_000_000, blocks: 3912, mtimeNanos: 1_700_000_000_000_000_000),
            "/DCIM/100APPLE/IMG_0002.MOV": .file(size: 50_000_000, blocks: 97_660, mtimeNanos: 1_700_000_100_000_000_000),
            "/DCIM/101APPLE": .directory,
            "/DCIM/101APPLE/IMG_0100.JPG": .file(size: 1000, blocks: 8, mtimeNanos: 1_700_000_200_000_000_000),
            "/DCIM/.MISC": .unreadableDirectory,
        ]
    }

    func children(of path: String) -> [String] {
        let prefix = path == "/" ? "/" : path + "/"
        return files.keys.filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
            .map { String($0.dropFirst(prefix.count)) }
    }
}

final class FakeStream: ByteStream {
    enum Mode { case mux, lockdown, installation, afc }

    let device: FakeIOSDevice
    var readTimeout: TimeInterval?
    private var mode = Mode.mux
    private var inbox = Data()
    private var outbox = Data()
    private var listening = false
    private(set) var closed = false

    init(device: FakeIOSDevice) {
        self.device = device
    }

    func write(_ data: Data) throws {
        if closed { throw IOSDeviceError.connectionClosed }
        inbox.append(data)
        try process()
    }

    func read(exactly count: Int) throws -> Data {
        if closed { throw IOSDeviceError.connectionClosed }
        guard outbox.count >= count else { throw IOSDeviceError.timeout }
        let chunk = Data(outbox.prefix(count))
        outbox.removeFirst(count)
        return chunk
    }

    func close() { closed = true }

    private func process() throws {
        while true {
            switch mode {
            case .mux:
                guard inbox.count >= 16 else { return }
                let header = try USBMux.decodeHeader(inbox)
                guard inbox.count >= Int(header.length) else { return }
                let body = Data(inbox.prefix(Int(header.length)).dropFirst(16))
                inbox.removeFirst(Int(header.length))
                try handleMux(Plist.decodeDictionary(body), tag: header.tag)
            case .lockdown, .installation:
                guard inbox.count >= 4 else { return }
                let length = Int(inbox.readBE(UInt32.self, at: 0))
                guard inbox.count >= 4 + length else { return }
                let body = Data(inbox.prefix(4 + length).dropFirst(4))
                inbox.removeFirst(4 + length)
                let message = try Plist.decodeDictionary(body)
                if mode == .lockdown { try handleLockdown(message) } else { try handleInstallation(message) }
            case .afc:
                guard inbox.count >= AFC.headerSize else { return }
                let header = try AFCPacket.decodeHeader(inbox)
                guard inbox.count >= Int(header.entireLength) else { return }
                let packet = Data(inbox.prefix(Int(header.entireLength)))
                inbox.removeFirst(Int(header.entireLength))
                let parameters = packet.dropFirst(AFC.headerSize).prefix(Int(header.thisLength) - AFC.headerSize)
                let path = String(decoding: parameters.prefix { $0 != 0 }, as: UTF8.self)
                handleAFC(operation: header.operation, path: path, number: header.packetNumber)
            }
        }
    }

    private func sendMux(_ message: [String: Any], tag: UInt32) throws {
        outbox.append(try USBMux.encode(message, tag: tag))
    }

    private func sendFramed(_ message: [String: Any]) throws {
        outbox.append(try PlistStreamConnection.frame(message))
    }

    private func handleMux(_ message: [String: Any], tag: UInt32) throws {
        let type = Plist.string(message["MessageType"]) ?? ""
        device.record("mux:\(type)")
        let attached: [String: Any] = [
            "MessageType": "Attached", "DeviceID": device.deviceID,
            "Properties": ["ConnectionType": "USB", "DeviceID": device.deviceID,
                           "SerialNumber": device.udid, "ProductID": 4776] as [String: Any],
        ]
        switch type {
        case "ListDevices":
            try sendMux(["DeviceList": [attached]], tag: tag)
        case "ReadPairRecord":
            if device.hasPairRecord, Plist.string(message["PairRecordID"]) == device.udid {
                try sendMux(["PairRecordData": device.pairRecordData], tag: tag)
            } else {
                try sendMux(["MessageType": "Result", "Number": 2], tag: tag)
            }
        case "ReadBUID":
            try sendMux(["BUID": device.buid], tag: tag)
        case "Connect":
            let port = Plist.int(message["PortNumber"]).map { Int($0) }
            if port == USBMux.wirePort(USBMux.lockdownPort) { mode = .lockdown }
            else if port == USBMux.wirePort(device.installationPort) { mode = .installation }
            else if port == USBMux.wirePort(device.afcPort) { mode = .afc }
            else {
                try sendMux(["MessageType": "Result", "Number": 3], tag: tag)
                return
            }
            try sendMux(["MessageType": "Result", "Number": 0], tag: tag)
        case "Listen":
            try sendMux(["MessageType": "Result", "Number": 0], tag: tag)
            try sendMux(attached, tag: 0)
            try sendMux(["MessageType": "Detached", "DeviceID": device.deviceID], tag: 0)
        default:
            try sendMux(["MessageType": "Result", "Number": 1], tag: tag)
        }
    }

    private var sessionStarted = false

    private func handleLockdown(_ message: [String: Any]) throws {
        let request = Plist.string(message["Request"]) ?? ""
        device.record("lockdown:\(request)")
        switch request {
        case "QueryType":
            try sendFramed(["Request": request, "Type": "com.apple.mobile.lockdown"])
        case "StartSession":
            device.setStartSession(message)
            if let error = device.startSessionError {
                try sendFramed(["Request": request, "Error": error])
            } else if Plist.string(message["HostID"]) != device.hostID {
                try sendFramed(["Request": request, "Error": "InvalidHostID"])
            } else {
                sessionStarted = true
                try sendFramed(["Request": request, "SessionID": "SESSION", "EnableSessionSSL": true])
            }
        case "GetValue":
            guard sessionStarted else {
                try sendFramed(["Request": request, "Error": "SessionInactive"])
                return
            }
            if Plist.string(message["Domain"]) == "com.apple.disk_usage", device.takeDiskUsageDrop() {
                closed = true
                return
            }
            let value: Any
            switch Plist.string(message["Domain"]) {
            case nil:
                value = ["DeviceName": device.deviceName, "ProductType": "iPhone15,2", "ProductVersion": "26.1",
                         "DeviceClass": "iPhone", "UniqueDeviceID": device.udid]
            case "com.apple.disk_usage":
                value = ["TotalDiskCapacity": 256_000_000_000 as Int64, "TotalDataCapacity": 240_000_000_000 as Int64,
                         "TotalSystemCapacity": 16_000_000_000 as Int64, "AmountDataAvailable": 100_000_000_000 as Int64,
                         "TotalDataAvailable": 101_000_000_000 as Int64, "PhotoUsage": 0, "CameraUsage": 0] as [String: Any]
            case "com.apple.disk_usage.factory":
                value = ["TotalDiskCapacity": 256_000_000_000 as Int64, "MobileApplicationUsage": 30_000_000_000 as Int64] as [String: Any]
            default:
                try sendFramed(["Request": request, "Error": "MissingValue"])
                return
            }
            try sendFramed(["Request": request, "Value": value])
        case "StartService":
            if let error = device.startServiceError {
                try sendFramed(["Request": request, "Error": error])
                return
            }
            switch Plist.string(message["Service"]) {
            case InstallationProxy.serviceName:
                try sendFramed(["Request": request, "Port": Int(device.installationPort), "EnableServiceSSL": false])
            case AFC.serviceName:
                try sendFramed(["Request": request, "Port": Int(device.afcPort), "EnableServiceSSL": device.afcUsesSSL])
            default:
                try sendFramed(["Request": request, "Error": "InvalidService"])
            }
        case "StopSession":
            break
        default:
            try sendFramed(["Request": request, "Error": "UnknownRequest"])
        }
    }

    private func handleInstallation(_ message: [String: Any]) throws {
        device.record("instproxy:\(Plist.string(message["Command"]) ?? "")")
        if Plist.string(message["Command"]) == "Uninstall" {
            let id = Plist.string(message["ApplicationIdentifier"]) ?? ""
            device.record("uninstall:\(id)")
            guard device.apps.contains(where: { Plist.string($0["CFBundleIdentifier"]) == id }) else {
                try sendFramed(["Error": "APIInternalError", "ErrorDescription": "Could not find \(id)"])
                return
            }
            try sendFramed(["Status": "RemovingApplication", "PercentComplete": 50])
            try sendFramed(["Status": "Complete"])
            return
        }
        device.setBrowse(Plist.dict(message["ClientOptions"]) ?? [:])
        let apps = device.apps
        let half = apps.count / 2
        try sendFramed(["Status": "BrowsingApplications", "CurrentList": Array(apps.prefix(half)), "Total": apps.count])
        try sendFramed(["Status": "BrowsingApplications", "CurrentList": Array(apps.dropFirst(half)), "Total": apps.count])
        try sendFramed(["Status": "Complete"])
    }

    private func handleAFC(operation: UInt64, path: String, number: UInt64) {
        device.record("afc:\(operation):\(path)")
        func status(_ code: UInt64) {
            var parameters = Data()
            parameters.appendLE(code)
            outbox.append(AFCPacket(operation: AFC.Operation.status.rawValue, packetNumber: number, parameters: parameters).encode())
        }
        func data(_ strings: [String]) {
            var payload = Data()
            for string in strings { payload.append(Data(string.utf8)); payload.append(0) }
            outbox.append(AFCPacket(operation: AFC.Operation.data.rawValue, packetNumber: number, payload: payload).encode())
        }
        guard let entry = device.files[path] else { return status(AFC.objectNotFound) }
        switch (operation, entry) {
        case (AFC.Operation.readDirectory.rawValue, .directory):
            data([".", ".."] + device.children(of: path))
        case (AFC.Operation.readDirectory.rawValue, .unreadableDirectory):
            status(AFC.permissionDenied)
        case (AFC.Operation.getFileInfo.rawValue, .directory), (AFC.Operation.getFileInfo.rawValue, .unreadableDirectory):
            data(["st_size", "160", "st_blocks", "0", "st_nlink", "5", "st_ifmt", "S_IFDIR", "st_mtime", "1700000000000000000"])
        case (AFC.Operation.getFileInfo.rawValue, .file(let size, let blocks, let mtime)):
            data(["st_size", "\(size)", "st_blocks", "\(blocks)", "st_nlink", "1", "st_ifmt", "S_IFREG", "st_mtime", "\(mtime)"])
        default:
            status(7)
        }
    }
}
