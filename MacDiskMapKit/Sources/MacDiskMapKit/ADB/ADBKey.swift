import Foundation

/// Converts an RSA public key into the format adbd stores in `adb_keys`: base64 of
/// `{ u32 words; u32 n0inv; u32 n[words]; u32 rr[words]; u32 exponent }` (all little-endian),
/// where n0inv = -1/n[0] mod 2^32 and rr = (2^(32·words))^2 mod n.
public enum ADBPublicKeyEncoder {
    public enum KeyError: Error, Equatable {
        case unsupportedKey(String)
        case malformedDER
    }

    /// Encodes a 2048-bit modulus (big-endian bytes; a leading zero byte is fine) and exponent.
    public static func androidKeyBytes(modulus: [UInt8], exponent: UInt32) throws -> [UInt8] {
        var n = Array(modulus.drop { $0 == 0 })
        guard n.count == 256 else { throw KeyError.unsupportedKey("expected a 2048-bit RSA key, got \(n.count * 8) bits") }
        n.reverse() // little-endian bytes
        let words = 64
        var nWords = [UInt32](repeating: 0, count: words)
        for i in 0..<words {
            nWords[i] = UInt32(n[4 * i]) | UInt32(n[4 * i + 1]) << 8 | UInt32(n[4 * i + 2]) << 16 | UInt32(n[4 * i + 3]) << 24
        }
        guard nWords[0] & 1 == 1 else { throw KeyError.unsupportedKey("even modulus") }

        // Inverse of n[0] modulo 2^32 by Newton's iteration (each step doubles the correct bits).
        var inverse: UInt32 = 1
        for _ in 0..<5 { inverse = inverse &* (2 &- nWords[0] &* inverse) }
        let n0inv = 0 &- inverse

        // rr = 2^4096 mod n, by doubling 1 that many times and subtracting n whenever it overflows.
        var r = [UInt32](repeating: 0, count: words + 1)
        r[0] = 1
        let nExtended = nWords + [0]
        for _ in 0..<(2 * 32 * words) {
            var carry: UInt32 = 0
            for i in 0..<r.count {
                let value = r[i]
                r[i] = value << 1 | carry
                carry = value >> 31
            }
            if compare(r, nExtended) >= 0 { subtract(&r, nExtended) }
        }

        var out: [UInt8] = []
        out.reserveCapacity(524)
        func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        put(UInt32(words))
        put(n0inv)
        nWords.forEach(put)
        r.prefix(words).forEach(put)
        put(exponent)
        return out
    }

    /// The text adbd expects after AUTH(RSAPUBLICKEY): base64 key, a space, and a label shown on the phone.
    public static func androidPublicKeyString(modulus: [UInt8], exponent: UInt32, label: String) throws -> String {
        let bytes = try androidKeyBytes(modulus: modulus, exponent: exponent)
        return Data(bytes).base64EncodedString() + " " + label
    }

    /// Reads (modulus, exponent) from a PKCS#1 `RSAPublicKey` DER blob: SEQUENCE { INTEGER n, INTEGER e }.
    public static func parsePKCS1PublicKey(_ der: [UInt8]) throws -> (modulus: [UInt8], exponent: UInt32) {
        var index = 0
        func readLength() throws -> Int {
            guard index < der.count else { throw KeyError.malformedDER }
            let first = der[index]; index += 1
            if first < 0x80 { return Int(first) }
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4, index + count <= der.count else { throw KeyError.malformedDER }
            var length = 0
            for _ in 0..<count { length = length << 8 | Int(der[index]); index += 1 }
            return length
        }
        func readInteger() throws -> [UInt8] {
            guard index < der.count, der[index] == 0x02 else { throw KeyError.malformedDER }
            index += 1
            let length = try readLength()
            guard length > 0, index + length <= der.count else { throw KeyError.malformedDER }
            defer { index += length }
            return Array(der[index..<index + length])
        }
        guard der.first == 0x30 else { throw KeyError.malformedDER }
        index = 1
        let sequenceLength = try readLength()
        guard index + sequenceLength <= der.count else { throw KeyError.malformedDER }
        let modulus = try readInteger()
        let exponentBytes = Array(try readInteger().drop { $0 == 0 })
        guard exponentBytes.count <= 4 else { throw KeyError.unsupportedKey("exponent too large") }
        let exponent = exponentBytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (modulus, exponent)
    }

    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] {
            return a[i] > b[i] ? 1 : -1
        }
        return 0
    }

    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let lhs = UInt64(a[i])
            let rhs = UInt64(b[i]) + borrow
            if lhs >= rhs {
                a[i] = UInt32(lhs - rhs)
                borrow = 0
            } else {
                a[i] = UInt32(lhs + (1 << 32) - rhs)
                borrow = 1
            }
        }
    }
}

#if canImport(Security)
import Security

/// This Mac's ADB key: an RSA-2048 key kept in Application Support/MacDiskMap/adbkey (PKCS#1 DER,
/// readable only by the user). The phone remembers it after "Always allow from this computer".
public final class ADBKeyStore: ADBSigner {
    public let androidPublicKey: String
    private let privateKey: SecKey

    public static var defaultLocation: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("MacDiskMap", isDirectory: true).appendingPathComponent("adbkey")
    }

    /// Loads the key, creating and saving a new one the first time.
    public static func loadOrCreate(at url: URL = defaultLocation, label: String? = nil) throws -> ADBKeyStore {
        let importAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        // Not kSecAttrIsPermanent: the key lives in the file, not the keychain.
        let createAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var error: Unmanaged<CFError>?
        let key: SecKey
        if let data = try? Data(contentsOf: url),
           let existing = SecKeyCreateWithData(data as CFData, importAttributes as CFDictionary, &error) {
            key = existing
        } else {
            guard let created = SecKeyCreateRandomKey(createAttributes as CFDictionary, &error) else {
                throw ADBError.protocolError("couldn't create a debugging key: \(Self.describe(error))")
            }
            guard let data = SecKeyCopyExternalRepresentation(created, &error) as Data? else {
                throw ADBError.protocolError("couldn't save the debugging key: \(Self.describe(error))")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            key = created
        }
        guard let publicKey = SecKeyCopyPublicKey(key),
              let publicData = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw ADBError.protocolError("couldn't read the debugging key: \(Self.describe(error))")
        }
        let (modulus, exponent) = try ADBPublicKeyEncoder.parsePKCS1PublicKey(Array(publicData))
        let name = label ?? "\(NSUserName())@MacDiskMap"
        let text = try ADBPublicKeyEncoder.androidPublicKeyString(modulus: modulus, exponent: exponent, label: name)
        return ADBKeyStore(privateKey: key, androidPublicKey: text)
    }

    private init(privateKey: SecKey, androidPublicKey: String) {
        self.privateKey = privateKey
        self.androidPublicKey = androidPublicKey
    }

    public func sign(token: [UInt8]) throws -> [UInt8] {
        var error: Unmanaged<CFError>?
        // adbd verifies with RSA_verify(NID_sha1, token, ...): the token is used as the SHA-1 digest.
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureDigestPKCS1v15SHA1,
                                                    Data(token) as CFData, &error) as Data? else {
            throw ADBError.protocolError("couldn't sign the phone's auth token: \(Self.describe(error))")
        }
        return Array(signature)
    }

    private static func describe(_ error: Unmanaged<CFError>?) -> String {
        guard let error = error?.takeRetainedValue() else { return "unknown error" }
        return (error as Error).localizedDescription
    }
}
#endif
