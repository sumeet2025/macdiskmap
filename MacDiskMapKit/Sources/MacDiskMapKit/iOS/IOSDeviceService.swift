import Foundation

/// Reads an iPhone or iPad over USB through macOS's usbmuxd, using the pairing macOS already
/// made when the user tapped Trust. Blocking: call from a background task. Strictly read-only:
/// lockdownd GetValue, installation_proxy Browse, and AFC ReadDirectory/GetFileInfo.
public struct IOSDeviceService: Sendable {
    public typealias Opener = @Sendable (_ path: String, _ readTimeout: TimeInterval?) throws -> ByteStream

    public var socketPath: String
    public var tls: IOSTLSUpgrader?
    public var label = "MacDiskMap"
    private let open: Opener

    public init(socketPath: String = USBMux.defaultSocketPath,
                tls: IOSTLSUpgrader? = IOSPlatformTLS.upgrader,
                open: @escaping Opener = { try POSIXSocketStream.connectUnix(path: $0, readTimeout: $1) }) {
        self.socketPath = socketPath
        self.tls = tls
        self.open = open
    }

    private func mux(readTimeout: TimeInterval? = 30) throws -> USBMuxClient {
        USBMuxClient(stream: try open(socketPath, readTimeout))
    }

    public func listDevices() throws -> [USBMuxDevice] {
        let client = try mux()
        defer { client.stream.close() }
        return try client.listDevices()
    }

    /// The USB connection of the device with this UDID (Wi-Fi only if there's no cable).
    public func device(udid: String) throws -> USBMuxDevice {
        let matches = try listDevices().filter { $0.udid == udid }
        guard let device = matches.first(where: \.isUSB) ?? matches.first else { throw IOSDeviceError.notConnected }
        return device
    }

    /// The pair record and the BUID to start sessions with.
    public func pairing(udid: String) throws -> (record: PairRecord, systemBUID: String) {
        let client = try mux()
        defer { client.stream.close() }
        let record = try client.readPairRecord(udid: udid)
        let buid = try record.systemBUID ?? client.readBUID()
        return (record, buid)
    }

    /// Opens a tunnel to `port` on the device.
    public func connect(deviceID: Int, port: UInt16, readTimeout: TimeInterval? = 30) throws -> ByteStream {
        let client = try mux(readTimeout: readTimeout)
        do {
            try client.connect(deviceID: deviceID, port: port)
        } catch {
            client.stream.close()
            throw error
        }
        return client.stream
    }

    /// A lockdownd connection with a session started (and TLS on, if the device wants it).
    public func openLockdown(udid: String) throws -> LockdownClient {
        let device = try device(udid: udid)
        let pairing = try pairing(udid: udid)
        let stream = try connect(deviceID: device.deviceID, port: USBMux.lockdownPort)
        let lockdown = LockdownClient(stream: stream, label: label)
        do {
            let type = try lockdown.queryType()
            guard type == "com.apple.mobile.lockdown" else {
                throw IOSDeviceError.protocolError("port \(USBMux.lockdownPort) answered as \(type)")
            }
            try lockdown.startSession(record: pairing.record, systemBUID: pairing.systemBUID, tls: tls)
        } catch {
            lockdown.close()
            throw error
        }
        return lockdown
    }

    /// Starts a service through lockdownd and connects to it.
    public func openService(_ name: String, udid: String, readTimeout: TimeInterval? = 60) throws -> ByteStream {
        let device = try device(udid: udid)
        let lockdown = try openLockdown(udid: udid)
        let service: (port: UInt16, ssl: Bool)
        do {
            service = try lockdown.startService(name)
        } catch {
            lockdown.close()
            throw error
        }
        lockdown.close()
        let stream = try connect(deviceID: device.deviceID, port: service.port, readTimeout: readTimeout)
        guard service.ssl else { return stream }
        guard let tls else {
            stream.close()
            throw IOSDeviceError.tlsUnavailable
        }
        do {
            return try tls(stream, try pairing(udid: udid).record)
        } catch {
            stream.close()
            throw error
        }
    }

    /// Name, model, iOS version and storage figures.
    public func readOverview(udid: String) throws -> IOSDeviceOverview {
        let lockdown = try openLockdown(udid: udid)
        defer { lockdown.close() }
        let general = Plist.dict(try lockdown.getValue()) ?? [:]
        func domain(_ name: String) throws -> [String: Any]? {
            do {
                return Plist.dict(try lockdown.getValue(domain: name))
            } catch IOSDeviceError.lockdown {
                return nil
            }
        }
        let usage = try domain("com.apple.disk_usage")
        let factory = try domain("com.apple.disk_usage.factory")
        guard usage != nil || factory != nil else {
            throw IOSDeviceError.protocolError("the device didn't report its storage")
        }
        return IOSDeviceOverview.parse(general: general, usage: usage ?? [:], factory: factory ?? [:])
    }

    /// Installed apps with their sizes. iOS works the sizes out on request, which can take a while.
    public func readApps(udid: String) throws -> [IOSApp] {
        let stream = try openService(InstallationProxy.serviceName, udid: udid, readTimeout: 300)
        let connection = PlistStreamConnection(stream: stream)
        defer { connection.close() }
        return try InstallationProxy.browse(connection)
    }

    /// Uninstalls one user app, with all its documents and data. Uses its own service connection.
    public func uninstall(udid: String, bundleID: String, onProgress: (Int) -> Void = { _ in }) throws {
        let stream = try openService(InstallationProxy.serviceName, udid: udid, readTimeout: 300)
        let connection = PlistStreamConnection(stream: stream)
        defer { connection.close() }
        try InstallationProxy.uninstall(connection, bundleID: bundleID, onProgress: onProgress)
    }

    /// Scans the Camera Roll (/DCIM in the media area) over AFC.
    public func scanCameraRoll(udid: String, rootURL: URL, rootName: String = "Camera Roll",
                               isCancelled: () -> Bool = { false },
                               progress: ((ScanProgress) -> Void)? = nil) throws -> ScanResult {
        let client = AFCClient(stream: try openService(AFC.serviceName, udid: udid))
        defer { client.close() }
        return try AFCScanner().scan(client: client, rootPath: "/DCIM", rootURL: rootURL, rootName: rootName,
                                     isCancelled: isCancelled, progress: progress)
    }
}

/// Tries the built-in connection first and falls back to the libimobiledevice tools when the
/// built-in one can't do TLS or reach usbmuxd and the tools are installed.
public enum IOSDeviceReader {
    public static let nativeSource = "USB"

    public static func overview(udid: String, service: IOSDeviceService,
                                tools: IMobileDeviceTools? = IMobileDeviceTools.locate()) throws -> (IOSDeviceOverview, String) {
        do {
            return (try service.readOverview(udid: udid), nativeSource)
        } catch let error as IOSDeviceError where error.allowsToolFallback {
            guard let tools else { throw error }
            return (try tools.readOverview(udid: udid), tools.sourceName)
        }
    }

    /// Uninstalls through the backend that read the app list: the libimobiledevice tools when
    /// `viaTools`, otherwise the built-in connection (falling back to the tools like the reads do).
    public static func uninstall(udid: String, bundleID: String, viaTools: Bool, service: IOSDeviceService,
                                 tools: IMobileDeviceTools? = IMobileDeviceTools.locate()) throws {
        if viaTools, let tools {
            return try tools.uninstall(udid: udid, bundleID: bundleID)
        }
        do {
            try service.uninstall(udid: udid, bundleID: bundleID)
        } catch let error as IOSDeviceError where error.allowsToolFallback {
            guard let tools else { throw error }
            try tools.uninstall(udid: udid, bundleID: bundleID)
        }
    }

    public static func apps(udid: String, service: IOSDeviceService,
                            tools: IMobileDeviceTools? = IMobileDeviceTools.locate()) throws -> ([IOSApp], String) {
        do {
            return (try service.readApps(udid: udid), nativeSource)
        } catch let error as IOSDeviceError where error.allowsToolFallback {
            guard let tools else { throw error }
            return (try tools.readApps(udid: udid), tools.sourceName)
        }
    }
}
