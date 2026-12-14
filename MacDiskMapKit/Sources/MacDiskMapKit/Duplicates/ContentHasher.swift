import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Streaming SHA-256 for the duplicate finder: CryptoKit on macOS (hardware-accelerated), the
/// kit's own `SHA256Hasher` elsewhere (Linux, for tests).
struct ContentHasher {
    #if canImport(CryptoKit)
    private var hasher = CryptoKit.SHA256()

    mutating func update(_ data: Data) { hasher.update(data: data) }

    mutating func finalizeHex() -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    #else
    private var hasher = SHA256Hasher()

    mutating func update(_ data: Data) { data.withUnsafeBytes { hasher.update($0) } }

    mutating func finalizeHex() -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    #endif

    static func hex(_ data: Data) -> String {
        var hasher = ContentHasher()
        hasher.update(data)
        return hasher.finalizeHex()
    }
}
