import Foundation

/// Starts TLS on an existing connection, using the pair record's host certificate and key as the
/// client identity. On macOS this is `IOSPlatformTLS.upgrader`; tests pass a plain pass-through.
public typealias IOSTLSUpgrader = @Sendable (ByteStream, PairRecord) throws -> ByteStream

/// lockdownd (port 62078): device values and starting services. Messages are 4-byte big-endian
/// length + XML plist. After StartSession the connection switches to TLS when the device asks.
public final class LockdownClient {
    public let label: String
    let connection: PlistStreamConnection
    public private(set) var sessionID: String?

    public init(stream: ByteStream, label: String = "MacDiskMap") {
        self.connection = PlistStreamConnection(stream: stream)
        self.label = label
    }

    public var stream: ByteStream { connection.stream }

    /// Sends a request and returns the reply, throwing if the reply carries an `Error`.
    public func request(_ name: String, _ fields: [String: Any] = [:]) throws -> [String: Any] {
        var message = fields
        message["Label"] = label
        message["Request"] = name
        try connection.send(message)
        let reply = try connection.receive()
        if let error = Plist.string(reply["Error"]) {
            throw Self.error(for: error)
        }
        return reply
    }

    /// "com.apple.mobile.lockdown" when this is really lockdownd.
    public func queryType() throws -> String {
        let reply = try request("QueryType")
        return Plist.string(reply["Type"]) ?? ""
    }

    public func startSession(record: PairRecord, systemBUID: String, tls: IOSTLSUpgrader?) throws {
        let reply = try request("StartSession", [
            "HostID": record.hostID,
            "SystemBUID": systemBUID,
            "ProtocolVersion": "2",
        ])
        sessionID = Plist.string(reply["SessionID"])
        if Plist.bool(reply["EnableSessionSSL"]) ?? false {
            guard let tls else { throw IOSDeviceError.tlsUnavailable }
            connection.replaceStream(try tls(connection.stream, record))
        }
    }

    /// A value, or with `key == nil` the whole domain as a dictionary.
    public func getValue(domain: String? = nil, key: String? = nil) throws -> Any? {
        var fields: [String: Any] = [:]
        if let domain { fields["Domain"] = domain }
        if let key { fields["Key"] = key }
        return try request("GetValue", fields)["Value"]
    }

    /// Starts a service on the device and returns the port to connect to through usbmuxd.
    public func startService(_ name: String) throws -> (port: UInt16, ssl: Bool) {
        let reply = try request("StartService", ["Service": name])
        guard let port = Plist.int(reply["Port"]), port > 0, port <= Int64(UInt16.max) else {
            throw IOSDeviceError.protocolError("no port for \(name)")
        }
        return (UInt16(port), Plist.bool(reply["EnableServiceSSL"]) ?? false)
    }

    /// Ends the session (best effort) and closes the connection.
    public func close() {
        if let sessionID {
            let message: [String: Any] = ["Label": label, "Request": "StopSession", "SessionID": sessionID]
            try? connection.send(message)
            self.sessionID = nil
        }
        connection.close()
    }

    /// Maps lockdownd's error strings.
    public static func error(for code: String) -> IOSDeviceError {
        switch code {
        case "PasswordProtected", "EscrowLocked", "DeviceLocked": return .locked
        case "PairingDialogResponsePending": return .pairingPending
        case "UserDeniedPairing": return .pairingDenied
        case "InvalidHostID", "InvalidPairRecord", "NotPaired": return .invalidHostID
        default: return .lockdown(code)
        }
    }
}

/// Name, model and storage figures read from lockdownd.
public struct IOSDeviceOverview: Sendable, Equatable {
    public var name: String
    public var productType: String?
    public var productVersion: String?
    /// "iPhone", "iPad", "iPod".
    public var deviceClass: String?
    public var usage: IOSDiskUsage

    public init(name: String, productType: String? = nil, productVersion: String? = nil,
                deviceClass: String? = nil, usage: IOSDiskUsage) {
        self.name = name
        self.productType = productType
        self.productVersion = productVersion
        self.deviceClass = deviceClass
        self.usage = usage
    }

    /// From the general lockdown values and the disk usage domains.
    public static func parse(general: [String: Any], usage: [String: Any], factory: [String: Any]) -> IOSDeviceOverview {
        let deviceClass = Plist.string(general["DeviceClass"])
        return IOSDeviceOverview(
            name: Plist.string(general["DeviceName"]) ?? deviceClass ?? "iPhone",
            productType: Plist.string(general["ProductType"]),
            productVersion: Plist.string(general["ProductVersion"]),
            deviceClass: deviceClass,
            usage: IOSDiskUsage.parse(usage: usage, factory: factory))
    }
}
