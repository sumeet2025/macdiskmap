import Foundation

/// Property-list helpers for the usbmuxd, lockdownd and installation_proxy protocols.
public enum Plist {
    public static func encode(_ object: [String: Any]) throws -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        } catch {
            throw IOSDeviceError.protocolError("couldn't encode a message (\(error.localizedDescription))")
        }
    }

    /// Decodes an XML or binary property list whose top level is a dictionary.
    public static func decodeDictionary(_ data: Data) throws -> [String: Any] {
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw IOSDeviceError.protocolError("couldn't read a message (\(error.localizedDescription))")
        }
        guard let dictionary = dict(object) else {
            throw IOSDeviceError.protocolError("a message wasn't a dictionary")
        }
        return dictionary
    }

    public static func decodeArray(_ data: Data) throws -> [Any] {
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw IOSDeviceError.protocolError("couldn't read a list (\(error.localizedDescription))")
        }
        guard let list = array(object) else { throw IOSDeviceError.protocolError("expected a list") }
        return list
    }

    public static func int(_ value: Any?) -> Int64? {
        switch value {
        case let v as Int: return Int64(v)
        case let v as Int64: return v
        case let v as Int32: return Int64(v)
        case let v as UInt64: return Int64(clamping: v)
        case let v as UInt32: return Int64(v)
        case let v as UInt: return Int64(clamping: v)
        case let v as Double: return v.isFinite ? Int64(exactly: v.rounded()) : nil
        case let v as NSNumber: return v.int64Value
        case let v as String: return Int64(v.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    public static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let v as Bool: return v
        case let v as NSNumber: return v.boolValue
        case let v as Int: return v != 0
        case let v as String: return ["true", "yes", "1"].contains(v.lowercased())
        default: return nil
        }
    }

    public static func string(_ value: Any?) -> String? {
        switch value {
        case let v as String: return v
        case let v as NSString: return v as String
        default: return nil
        }
    }

    public static func data(_ value: Any?) -> Data? {
        switch value {
        case let v as Data: return v
        case let v as NSData: return v as Data
        default: return nil
        }
    }

    public static func dict(_ value: Any?) -> [String: Any]? {
        if let v = value as? [String: Any] { return v }
        if let v = value as? NSDictionary {
            var out: [String: Any] = [:]
            for (key, item) in v { if let key = key as? String { out[key] = item } }
            return out
        }
        return nil
    }

    public static func array(_ value: Any?) -> [Any]? {
        if let v = value as? [Any] { return v }
        if let v = value as? NSArray { return v.map { $0 } }
        return nil
    }
}

/// PEM to DER (base64 between the BEGIN and END lines).
public enum PEM {
    public static func der(from pem: Data) -> Data? {
        let text = String(decoding: pem, as: UTF8.self)
        var body = ""
        var inside = false
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("-----BEGIN") { inside = true; continue }
            if trimmed.hasPrefix("-----END") { break }
            if inside { body += trimmed }
        }
        guard !body.isEmpty else { return nil }
        return Data(base64Encoded: body)
    }
}

// MARK: - Little/big-endian helpers

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    /// Reads an unsigned integer at `offset` from the start of the data (not `startIndex`).
    func readLE<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type, at offset: Int) -> T {
        var value: T = 0
        let size = MemoryLayout<T>.size
        for i in 0..<size {
            value |= T(self[startIndex + offset + i]) << (8 * i)
        }
        return value
    }

    func readBE<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type, at offset: Int) -> T {
        var value: T = 0
        let size = MemoryLayout<T>.size
        for i in 0..<size {
            value = (value << 8) | T(self[startIndex + offset + i])
        }
        return value
    }
}
