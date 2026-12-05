import Foundation

/// One ADB packet: a 24-byte little-endian header followed by an optional payload.
///
/// Written from the protocol description in AOSP's `packages/modules/adb/protocol.txt`.
public struct ADBMessage: Equatable, Sendable {
    public static let headerSize = 24

    public enum Command: UInt32, Sendable {
        case connect = 0x4E58_4E43 // "CNXN"
        case auth = 0x4854_5541    // "AUTH"
        case open = 0x4E45_504F    // "OPEN"
        case okay = 0x5941_4B4F    // "OKAY"
        case close = 0x4553_4C43   // "CLSE"
        case write = 0x4554_5257   // "WRTE"
        case startTLS = 0x534C_5453 // "STLS"
        case sync = 0x434E_5953    // "SYNC" (obsolete)
    }

    /// AUTH packet types (arg0).
    public enum AuthType {
        public static let token: UInt32 = 1
        public static let signature: UInt32 = 2
        public static let rsaPublicKey: UInt32 = 3
    }

    /// Protocol version this client speaks; devices at this version skip the payload checksum.
    public static let version: UInt32 = 0x0100_0001
    /// Largest payload this client accepts.
    public static let maxPayload: UInt32 = 256 * 1024

    public var command: UInt32
    public var arg0: UInt32
    public var arg1: UInt32
    public var payload: [UInt8]

    public init(_ command: Command, _ arg0: UInt32, _ arg1: UInt32, payload: [UInt8] = []) {
        self.init(rawCommand: command.rawValue, arg0, arg1, payload: payload)
    }

    public init(rawCommand: UInt32, _ arg0: UInt32, _ arg1: UInt32, payload: [UInt8] = []) {
        self.command = rawCommand
        self.arg0 = arg0
        self.arg1 = arg1
        self.payload = payload
    }

    public var knownCommand: Command? { Command(rawValue: command) }

    /// Payload as text, without a trailing NUL.
    public var payloadString: String {
        var bytes = payload
        while bytes.last == 0 { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Sum of payload bytes; older (0x01000000) devices check it, newer ones ignore it.
    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        bytes.reduce(UInt32(0)) { $0 &+ UInt32($1) }
    }

    public func encodedHeader() -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(Self.headerSize)
        for value in [command, arg0, arg1, UInt32(payload.count), Self.checksum(payload), command ^ 0xFFFF_FFFF] {
            withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
        }
        return out
    }

    public struct Header: Equatable, Sendable {
        public var command: UInt32
        public var arg0: UInt32
        public var arg1: UInt32
        public var dataLength: UInt32
        public var dataCheck: UInt32
    }

    public static func decodeHeader(_ bytes: ArraySlice<UInt8>) throws -> Header {
        guard bytes.count >= headerSize else { throw ADBError.protocolError("short header") }
        func word(_ index: Int) -> UInt32 {
            let base = bytes.startIndex + index * 4
            return UInt32(bytes[base]) | UInt32(bytes[base + 1]) << 8 | UInt32(bytes[base + 2]) << 16 | UInt32(bytes[base + 3]) << 24
        }
        let header = Header(command: word(0), arg0: word(1), arg1: word(2), dataLength: word(3), dataCheck: word(4))
        guard word(5) == header.command ^ 0xFFFF_FFFF else {
            throw ADBError.protocolError(String(format: "bad magic for command 0x%08X", header.command))
        }
        guard header.dataLength <= 16 * 1024 * 1024 else {
            throw ADBError.protocolError("payload of \(header.dataLength) bytes is too large")
        }
        return header
    }

    /// Readable command name, for errors.
    public static func name(_ command: UInt32) -> String {
        let bytes = withUnsafeBytes(of: command.littleEndian) { Array($0) }
        if bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) { return String(decoding: bytes, as: UTF8.self) }
        return String(format: "0x%08X", command)
    }
}

public enum ADBError: Error, LocalizedError, Equatable, Sendable {
    /// The phone isn't offering an ADB interface: USB debugging is off.
    case debuggingDisabled
    /// Another program (an adb server, Android Studio) holds the phone's ADB interface.
    case busy(owner: String?)
    /// The phone didn't accept this Mac's key (the "Allow USB debugging?" prompt was declined or ignored).
    case unauthorized
    case protocolError(String)
    case commandFailed(String)
    case timeout
    case disconnected
    /// The command-line adb tool failed.
    case adbTool(String)

    public var errorDescription: String? {
        switch self {
        case .debuggingDisabled:
            return "USB debugging is off on the phone."
        case .busy(let owner):
            let who = owner.map { " (\($0))" } ?? ""
            return "Another program is using the phone's USB debugging connection\(who), usually the adb server from Android Studio or Android platform tools. Run “adb kill-server” in Terminal or quit Android Studio, then click Try Again. If adb is installed, MacDiskMap can also read apps through it."
        case .unauthorized:
            return "The phone didn't allow USB debugging from this Mac. Unlock the phone, tap Allow on “Allow USB debugging?” (tick “Always allow from this computer”), then click Try Again."
        case .protocolError(let what):
            return "The phone's debugging connection sent something unexpected (\(what)). Unplug the phone and plug it back in."
        case .commandFailed(let what):
            return "The phone couldn't run the command: \(what)"
        case .timeout:
            return "The phone stopped answering over USB debugging. Unlock it, then unplug it and plug it back in."
        case .disconnected:
            return "The phone was disconnected."
        case .adbTool(let message):
            return "adb: \(message)"
        }
    }
}
