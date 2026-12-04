import Foundation

/// A PTP/MTP USB generic container: UINT32 length (including this 12-byte header), UINT16 type,
/// UINT16 code, UINT32 transaction ID, then the payload.
public struct MTPContainer: Equatable, Sendable {
    public static let headerSize = 12
    /// Length value some devices use for data phases over 4 GiB: read until a short packet.
    public static let unknownLength: UInt32 = 0xFFFF_FFFF

    public var type: MTPContainerType
    public var code: UInt16
    public var transactionID: UInt32
    public var payload: [UInt8]

    public init(type: MTPContainerType, code: UInt16, transactionID: UInt32, payload: [UInt8] = []) {
        self.type = type
        self.code = code
        self.transactionID = transactionID
        self.payload = payload
    }

    /// A command or response container with up to five UINT32 parameters.
    public init(type: MTPContainerType, code: UInt16, transactionID: UInt32, parameters: [UInt32]) {
        var writer = MTPWriter()
        for p in parameters.prefix(5) { writer.u32(p) }
        self.init(type: type, code: code, transactionID: transactionID, payload: writer.bytes)
    }

    public static func command(_ code: UInt16, transactionID: UInt32, parameters: [UInt32] = []) -> MTPContainer {
        MTPContainer(type: .command, code: code, transactionID: transactionID, parameters: parameters)
    }

    /// The payload read as UINT32 parameters (commands, responses, events).
    public var parameters: [UInt32] {
        var reader = MTPReader(payload)
        var result: [UInt32] = []
        while reader.remaining >= 4, let p = try? reader.u32() { result.append(p) }
        return result
    }

    public func encoded() -> [UInt8] {
        var writer = MTPWriter()
        writer.u32(UInt32(Self.headerSize + payload.count))
        writer.u16(type.rawValue)
        writer.u16(code)
        writer.u32(transactionID)
        writer.raw(payload)
        return writer.bytes
    }

    public struct Header: Equatable, Sendable {
        public var length: UInt32
        public var type: MTPContainerType
        public var code: UInt16
        public var transactionID: UInt32
    }

    /// Parses the 12-byte header at the start of `bytes`.
    public static func header(from bytes: [UInt8]) throws -> Header {
        guard bytes.count >= headerSize else {
            throw MTPError.malformed("container header needs 12 bytes, got \(bytes.count)")
        }
        var reader = MTPReader(bytes)
        let length = try reader.u32()
        let rawType = try reader.u16()
        let code = try reader.u16()
        let transactionID = try reader.u32()
        guard let type = MTPContainerType(rawValue: rawType) else {
            throw MTPError.malformed(String(format: "unknown container type 0x%04X", rawType))
        }
        guard length == unknownLength || length >= UInt32(headerSize) else {
            throw MTPError.malformed("container length \(length) is shorter than its header")
        }
        return Header(length: length, type: type, code: code, transactionID: transactionID)
    }

    /// Decodes one complete container (bytes beyond its length are ignored).
    public static func decode(_ bytes: [UInt8]) throws -> MTPContainer {
        let h = try header(from: bytes)
        let end: Int
        if h.length == unknownLength {
            end = bytes.count
        } else {
            end = Int(h.length)
            guard bytes.count >= end else {
                throw MTPError.malformed("container says \(h.length) bytes, got \(bytes.count)")
            }
        }
        return MTPContainer(type: h.type, code: h.code, transactionID: h.transactionID,
                            payload: Array(bytes[headerSize..<end]))
    }
}
