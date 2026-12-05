import Foundation

/// macOS's usbmuxd: lists connected iOS devices, hands out the pair records macOS created when
/// the user tapped Trust, and opens TCP-like tunnels to ports on a device.
///
/// Wire format: a 16-byte little-endian header (total length, version 1, message type 8 = plist,
/// tag) followed by an XML property list.
public enum USBMux {
    public static let defaultSocketPath = "/var/run/usbmuxd"
    public static let lockdownPort: UInt16 = 62078
    static let headerSize = 16
    static let plistVersion: UInt32 = 1
    static let plistMessageType: UInt32 = 8

    /// usbmuxd wants the port in network byte order inside an integer field.
    public static func wirePort(_ port: UInt16) -> Int { Int(port.bigEndian) }

    public static func encode(_ message: [String: Any], tag: UInt32) throws -> Data {
        let body = try Plist.encode(message)
        var data = Data()
        data.appendLE(UInt32(headerSize + body.count))
        data.appendLE(plistVersion)
        data.appendLE(plistMessageType)
        data.appendLE(tag)
        data.append(body)
        return data
    }

    public struct Header: Equatable {
        public var length: UInt32
        public var version: UInt32
        public var messageType: UInt32
        public var tag: UInt32
    }

    public static func decodeHeader(_ data: Data) throws -> Header {
        guard data.count >= headerSize else { throw IOSDeviceError.protocolError("short usbmuxd header") }
        let header = Header(length: data.readLE(UInt32.self, at: 0), version: data.readLE(UInt32.self, at: 4),
                            messageType: data.readLE(UInt32.self, at: 8), tag: data.readLE(UInt32.self, at: 12))
        guard header.length >= UInt32(headerSize), header.length < (32 << 20) else {
            throw IOSDeviceError.protocolError("usbmuxd message length \(header.length)")
        }
        return header
    }

    static func baseMessage(_ type: String) -> [String: Any] {
        [
            "MessageType": type,
            "ClientVersionString": "MacDiskMap",
            "ProgName": "MacDiskMap",
            "kLibUSBMuxVersion": 3,
        ]
    }

    /// Meaning of the `Number` in a usbmuxd `Result` message.
    static func resultError(_ number: Int64) -> IOSDeviceError {
        switch number {
        case 2: return .notConnected
        case 3: return .connectionRefused
        default: return .protocolError("usbmuxd result \(number)")
        }
    }
}

/// One device usbmuxd knows about.
public struct USBMuxDevice: Sendable, Hashable {
    public var deviceID: Int
    /// The UDID ("SerialNumber" in usbmuxd's properties).
    public var udid: String
    /// "USB" or "Network" (Wi-Fi sync).
    public var connectionType: String
    public var productID: Int?

    public init(deviceID: Int, udid: String, connectionType: String = "USB", productID: Int? = nil) {
        self.deviceID = deviceID
        self.udid = udid
        self.connectionType = connectionType
        self.productID = productID
    }

    public var isUSB: Bool { connectionType == "USB" }

    static func parse(_ entry: [String: Any]) -> USBMuxDevice? {
        let properties = Plist.dict(entry["Properties"]) ?? entry
        guard let id = Plist.int(entry["DeviceID"]) ?? Plist.int(properties["DeviceID"]),
              let udid = Plist.string(properties["SerialNumber"]), !udid.isEmpty else { return nil }
        return USBMuxDevice(deviceID: Int(id), udid: udid,
                            connectionType: Plist.string(properties["ConnectionType"]) ?? "USB",
                            productID: Plist.int(properties["ProductID"]).map { Int($0) })
    }
}

public enum USBMuxEvent: Sendable, Equatable {
    case attached(USBMuxDevice)
    case detached(deviceID: Int)
    case paired(deviceID: Int)
}

/// The keys and certificates macOS saved when the device trusted this Mac.
public struct PairRecord: Sendable, Equatable {
    public var hostID: String
    public var systemBUID: String?
    /// PEM.
    public var hostCertificate: Data
    /// PEM.
    public var hostPrivateKey: Data
    public var rootCertificate: Data?
    public var deviceCertificate: Data?

    public init(hostID: String, systemBUID: String?, hostCertificate: Data, hostPrivateKey: Data,
                rootCertificate: Data? = nil, deviceCertificate: Data? = nil) {
        self.hostID = hostID
        self.systemBUID = systemBUID
        self.hostCertificate = hostCertificate
        self.hostPrivateKey = hostPrivateKey
        self.rootCertificate = rootCertificate
        self.deviceCertificate = deviceCertificate
    }

    public static func parse(_ data: Data) throws -> PairRecord {
        let record = try Plist.decodeDictionary(data)
        guard let hostID = Plist.string(record["HostID"]),
              let certificate = Plist.data(record["HostCertificate"]),
              let key = Plist.data(record["HostPrivateKey"]) else {
            throw IOSDeviceError.noPairRecord
        }
        return PairRecord(hostID: hostID, systemBUID: Plist.string(record["SystemBUID"]),
                          hostCertificate: certificate, hostPrivateKey: key,
                          rootCertificate: Plist.data(record["RootCertificate"]),
                          deviceCertificate: Plist.data(record["DeviceCertificate"]))
    }
}

/// A conversation with usbmuxd over one socket. After `connect(deviceID:port:)` succeeds the
/// socket is a raw tunnel to the device and this client must not be used again.
public final class USBMuxClient {
    public let stream: ByteStream
    private var nextTag: UInt32 = 1

    public init(stream: ByteStream) {
        self.stream = stream
    }

    @discardableResult
    public func send(_ message: [String: Any]) throws -> UInt32 {
        let tag = nextTag
        nextTag &+= 1
        try stream.write(USBMux.encode(message, tag: tag))
        return tag
    }

    public func receive() throws -> (tag: UInt32, message: [String: Any]) {
        let header = try USBMux.decodeHeader(stream.read(exactly: USBMux.headerSize))
        let body = try stream.read(exactly: Int(header.length) - USBMux.headerSize)
        guard header.messageType == USBMux.plistMessageType else {
            throw IOSDeviceError.protocolError("usbmuxd message type \(header.messageType)")
        }
        return (header.tag, try Plist.decodeDictionary(body))
    }

    /// Sends a request and waits for the reply with the same tag.
    public func request(_ message: [String: Any]) throws -> [String: Any] {
        let tag = try send(message)
        for _ in 0..<64 {
            let reply = try receive()
            if reply.tag == tag { return reply.message }
        }
        throw IOSDeviceError.protocolError("usbmuxd never answered")
    }

    private func checkResult(_ reply: [String: Any]) throws {
        guard Plist.string(reply["MessageType"]) == "Result" else { return }
        let number = Plist.int(reply["Number"]) ?? -1
        if number != 0 { throw USBMux.resultError(number) }
    }

    public func listDevices() throws -> [USBMuxDevice] {
        let reply = try request(USBMux.baseMessage("ListDevices"))
        try checkResult(reply)
        return (Plist.array(reply["DeviceList"]) ?? []).compactMap { Plist.dict($0).flatMap(USBMuxDevice.parse) }
    }

    public func readPairRecord(udid: String) throws -> PairRecord {
        var message = USBMux.baseMessage("ReadPairRecord")
        message["PairRecordID"] = udid
        let reply = try request(message)
        guard let data = Plist.data(reply["PairRecordData"]) else { throw IOSDeviceError.noPairRecord }
        return try PairRecord.parse(data)
    }

    public func readBUID() throws -> String {
        let reply = try request(USBMux.baseMessage("ReadBUID"))
        try checkResult(reply)
        guard let buid = Plist.string(reply["BUID"]) else { throw IOSDeviceError.protocolError("no BUID") }
        return buid
    }

    /// Asks usbmuxd to connect to `port` on the device. On success the socket becomes the tunnel.
    public func connect(deviceID: Int, port: UInt16) throws {
        var message = USBMux.baseMessage("Connect")
        message["DeviceID"] = deviceID
        message["PortNumber"] = USBMux.wirePort(port)
        let reply = try request(message)
        guard Plist.string(reply["MessageType"]) == "Result" else {
            throw IOSDeviceError.protocolError("unexpected reply to Connect")
        }
        try checkResult(reply)
    }

    /// Starts receiving Attached/Detached notifications on this socket.
    public func listen() throws {
        let reply = try request(USBMux.baseMessage("Listen"))
        try checkResult(reply)
    }

    /// Blocks for the next notification after `listen()`. Returns nil for messages it doesn't know.
    public func nextEvent() throws -> USBMuxEvent? {
        let message = try receive().message
        switch Plist.string(message["MessageType"]) {
        case "Attached":
            return USBMuxDevice.parse(message).map { .attached($0) }
        case "Detached":
            return Plist.int(message["DeviceID"]).map { .detached(deviceID: Int($0)) }
        case "Paired":
            return Plist.int(message["DeviceID"]).map { .paired(deviceID: Int($0)) }
        default:
            return nil
        }
    }
}

/// Watches usbmuxd for devices being plugged in and out, on its own thread. Reconnects every few
/// seconds if usbmuxd goes away.
public final class USBMuxWatcher: @unchecked Sendable {
    public typealias Opener = @Sendable (String) throws -> ByteStream

    private let socketPath: String
    private let open: Opener
    private let onEvent: @Sendable (USBMuxEvent) -> Void
    private let onFailure: @Sendable (Error) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var current: ByteStream?
    private var thread: Thread?

    public init(socketPath: String = USBMux.defaultSocketPath,
                open: @escaping Opener = { try POSIXSocketStream.connectUnix(path: $0, readTimeout: nil) },
                onFailure: @escaping @Sendable (Error) -> Void = { _ in },
                onEvent: @escaping @Sendable (USBMuxEvent) -> Void) {
        self.socketPath = socketPath
        self.open = open
        self.onEvent = onEvent
        self.onFailure = onFailure
    }

    public func start() {
        lock.lock(); defer { lock.unlock() }
        guard thread == nil else { return }
        let thread = Thread { [self] in run() }
        thread.name = "MacDiskMap usbmuxd watcher"
        thread.qualityOfService = .utility
        self.thread = thread
        thread.start()
    }

    public func stop() {
        lock.lock()
        stopped = true
        let stream = current
        lock.unlock()
        stream?.close()
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func run() {
        while !isStopped {
            do {
                let stream = try open(socketPath)
                stream.readTimeout = nil
                lock.lock(); current = stream; lock.unlock()
                let client = USBMuxClient(stream: stream)
                try client.listen()
                while !isStopped {
                    if let event = try client.nextEvent() { onEvent(event) }
                }
                stream.close()
            } catch {
                if isStopped { break }
                onFailure(error)
                Thread.sleep(forTimeInterval: 3)
            }
        }
    }
}
