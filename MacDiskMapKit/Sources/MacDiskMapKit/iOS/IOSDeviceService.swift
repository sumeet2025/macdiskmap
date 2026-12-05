import Foundation

/// Reads an iPhone or iPad over USB through macOS's usbmuxd, using the pairing macOS already
/// made when the user tapped Trust. Blocking: call from a background task. Reads with lockdownd
/// GetValue, installation_proxy Browse and AFC ReadDirectory/GetFileInfo; the only change it can
/// make is installation_proxy Uninstall. Every call opens its own sockets and closes them.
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

    private func mux(readTimeout: TimeInterval? = 30, trace: IOSStepTrace?) throws -> USBMuxClient {
        trace?.enter(.usbmuxConnect, socketPath)
        return USBMuxClient(stream: try open(socketPath, readTimeout))
    }

    public func listDevices(trace: IOSStepTrace? = nil) throws -> [USBMuxDevice] {
        let client = try mux(trace: trace)
        defer { client.stream.close() }
        trace?.enter(.listDevices)
        return try client.listDevices()
    }

    /// The USB connection of the device with this UDID (Wi-Fi only if there's no cable). Asked
    /// fresh every time, since usbmuxd gives the device a new ID on every replug.
    public func device(udid: String, trace: IOSStepTrace? = nil) throws -> USBMuxDevice {
        let matches = try listDevices(trace: trace).filter { $0.udid == udid }
        guard let device = matches.first(where: \.isUSB) ?? matches.first else { throw IOSDeviceError.notConnected }
        return device
    }

    /// The pair record and the BUID to start sessions with.
    public func pairing(udid: String, trace: IOSStepTrace? = nil) throws -> (record: PairRecord, systemBUID: String) {
        let client = try mux(trace: trace)
        defer { client.stream.close() }
        trace?.enter(.readPairRecord)
        let record = try client.readPairRecord(udid: udid)
        let buid = try record.systemBUID ?? client.readBUID()
        return (record, buid)
    }

    /// Opens a tunnel to `port` on the device, on a socket of its own (never the Listen socket).
    public func connect(deviceID: Int, port: UInt16, readTimeout: TimeInterval? = 30,
                        trace: IOSStepTrace? = nil) throws -> ByteStream {
        let client = try mux(readTimeout: readTimeout, trace: trace)
        trace?.enter(.deviceConnect, "device \(deviceID), port \(port)")
        do {
            try client.connect(deviceID: deviceID, port: port)
        } catch {
            client.stream.close()
            throw error
        }
        return client.stream
    }

    /// A lockdownd connection with a session started (and TLS on, if the device wants it).
    public func openLockdown(udid: String, trace: IOSStepTrace? = nil) throws -> LockdownClient {
        let device = try device(udid: udid, trace: trace)
        let pairing = try pairing(udid: udid, trace: trace)
        let stream = try connect(deviceID: device.deviceID, port: USBMux.lockdownPort, trace: trace)
        let lockdown = LockdownClient(stream: stream, label: label)
        let upgrader: IOSTLSUpgrader? = tls.map { tls in
            { stream, record in
                trace?.enter(.tlsHandshake)
                return try tls(stream, record)
            }
        }
        do {
            trace?.enter(.queryType)
            let type = try lockdown.queryType()
            guard type == "com.apple.mobile.lockdown" else {
                throw IOSDeviceError.protocolError("port \(USBMux.lockdownPort) answered as \(type)")
            }
            trace?.enter(.startSession)
            try lockdown.startSession(record: pairing.record, systemBUID: pairing.systemBUID, tls: upgrader)
        } catch {
            lockdown.close()
            throw error
        }
        return lockdown
    }

    /// Starts a service through lockdownd and connects to it.
    public func openService(_ name: String, udid: String, readTimeout: TimeInterval? = 60,
                            trace: IOSStepTrace? = nil) throws -> ByteStream {
        let device = try device(udid: udid, trace: trace)
        let lockdown = try openLockdown(udid: udid, trace: trace)
        let service: (port: UInt16, ssl: Bool)
        do {
            trace?.enter(.startService, name)
            service = try lockdown.startService(name)
        } catch {
            lockdown.close()
            throw error
        }
        lockdown.close()
        let record = try pairing(udid: udid, trace: trace).record
        trace?.enter(.serviceConnect, name)
        let stream = try connect(deviceID: device.deviceID, port: service.port, readTimeout: readTimeout, trace: trace)
        guard service.ssl else { return stream }
        guard let tls else {
            stream.close()
            throw IOSDeviceError.tlsUnavailable
        }
        do {
            trace?.enter(.serviceTLS, name)
            return try tls(stream, record)
        } catch {
            stream.close()
            throw error
        }
    }

    /// iOS works out the disk usage figures on request; after apps change that can take a while.
    public static let diskUsageTimeout: TimeInterval = 120

    /// Name, model, iOS version and storage figures.
    public func readOverview(udid: String, trace: IOSStepTrace? = nil) throws -> IOSDeviceOverview {
        let lockdown = try openLockdown(udid: udid, trace: trace)
        defer { lockdown.close() }
        trace?.enter(.getValue, "general")
        let general = Plist.dict(try lockdown.getValue()) ?? [:]
        func domain(_ name: String) throws -> [String: Any]? {
            trace?.enter(.getValue, name)
            do {
                return Plist.dict(try lockdown.getValue(domain: name))
            } catch IOSDeviceError.lockdown {
                return nil
            }
        }
        lockdown.stream.readTimeout = Self.diskUsageTimeout
        let usage = try domain("com.apple.disk_usage")
        let factory = try domain("com.apple.disk_usage.factory")
        guard usage != nil || factory != nil else {
            throw IOSDeviceError.protocolError("the device didn't report its storage")
        }
        return IOSDeviceOverview.parse(general: general, usage: usage ?? [:], factory: factory ?? [:])
    }

    /// Installed apps with their sizes. iOS works the sizes out on request, which can take a while.
    public func readApps(udid: String, trace: IOSStepTrace? = nil) throws -> [IOSApp] {
        let stream = try openService(InstallationProxy.serviceName, udid: udid, readTimeout: 300, trace: trace)
        let connection = PlistStreamConnection(stream: stream)
        defer { connection.close() }
        trace?.enter(.browse)
        return try InstallationProxy.browse(connection)
    }

    /// Uninstalls one user app, with all its documents and data. Uses its own service connection.
    public func uninstall(udid: String, bundleID: String, trace: IOSStepTrace? = nil,
                          onProgress: (Int) -> Void = { _ in }) throws {
        let stream = try openService(InstallationProxy.serviceName, udid: udid, readTimeout: 300, trace: trace)
        let connection = PlistStreamConnection(stream: stream)
        defer { connection.close() }
        trace?.enter(.uninstall, bundleID)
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
/// built-in one can't do TLS or reach usbmuxd and the tools are installed. Every attempt opens
/// fresh sockets; a transient failure (connection closed, timeout) is retried once after a short
/// pause. Errors come back as IOSStepError naming the step that failed, and are logged.
public enum IOSDeviceReader {
    public static let nativeSource = "USB"
    public static let defaultRetryDelay: TimeInterval = 1.5

    public static func overview(udid: String, service: IOSDeviceService,
                                tools: IMobileDeviceTools? = IMobileDeviceTools.locate(),
                                retryDelay: TimeInterval = defaultRetryDelay) throws -> (IOSDeviceOverview, String) {
        try run("overview", retryDelay: retryDelay, native: { trace in
            (try service.readOverview(udid: udid, trace: trace), nativeSource)
        }, fallback: tools.map { tools in { (try tools.readOverview(udid: udid), tools.sourceName) } })
    }

    /// Uninstalls through the backend that read the app list: the libimobiledevice tools when
    /// `viaTools`, otherwise the built-in connection (falling back to the tools like the reads do).
    /// Only retried if it failed before the Uninstall command was sent.
    public static func uninstall(udid: String, bundleID: String, viaTools: Bool, service: IOSDeviceService,
                                 tools: IMobileDeviceTools? = IMobileDeviceTools.locate(),
                                 retryDelay: TimeInterval = defaultRetryDelay) throws {
        if viaTools, let tools {
            do {
                return try tools.uninstall(udid: udid, bundleID: bundleID)
            } catch {
                IOSLog.error("uninstall \(bundleID): libimobiledevice failed: \(error.localizedDescription)")
                throw IOSStepError(operation: "uninstall", step: IOSStep.tools.rawValue, underlying: error, attempts: 1)
            }
        }
        try run("uninstall \(bundleID)", retryDelay: retryDelay, native: { trace in
            try service.uninstall(udid: udid, bundleID: bundleID, trace: trace)
        }, fallback: tools.map { tools in { try tools.uninstall(udid: udid, bundleID: bundleID) } })
    }

    public static func apps(udid: String, service: IOSDeviceService,
                            tools: IMobileDeviceTools? = IMobileDeviceTools.locate(),
                            retryDelay: TimeInterval = defaultRetryDelay) throws -> ([IOSApp], String) {
        try run("apps", retryDelay: retryDelay, native: { trace in
            (try service.readApps(udid: udid, trace: trace), nativeSource)
        }, fallback: tools.map { tools in { (try tools.readApps(udid: udid), tools.sourceName) } })
    }

    static func run<T>(_ operation: String, retryDelay: TimeInterval,
                       native: (IOSStepTrace) throws -> T, fallback: (() throws -> T)?) throws -> T {
        var attempt = 1
        while true {
            let trace = IOSStepTrace(operation)
            do {
                return try native(trace)
            } catch {
                let step = trace.stepDescription
                IOSLog.error("\(operation): failed at \(step) (attempt \(attempt)): \(error.localizedDescription)")
                let deviceError = error.iosDeviceError
                if let deviceError, deviceError.allowsToolFallback, let fallback {
                    do {
                        return try fallback()
                    } catch let toolError {
                        IOSLog.error("\(operation): libimobiledevice failed too: \(toolError.localizedDescription)")
                        throw IOSStepError(operation: operation,
                                           step: "\(IOSStep.tools.rawValue), after the built-in connection failed at \(step): \(error.localizedDescription)",
                                           underlying: toolError, attempts: attempt)
                    }
                }
                // Never resend an uninstall that may have reached the device.
                let retryable = (deviceError?.isTransient ?? false) && trace.step != .uninstall
                if attempt == 1 && retryable {
                    attempt += 1
                    if retryDelay > 0 { Thread.sleep(forTimeInterval: retryDelay) }
                    continue
                }
                throw IOSStepError(operation: operation, step: step, underlying: error, attempts: attempt)
            }
        }
    }
}
