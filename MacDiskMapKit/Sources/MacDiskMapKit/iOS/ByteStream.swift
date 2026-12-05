import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A blocking, ordered byte stream: a usbmuxd socket, a tunnel to a device port, or TLS on top of one.
public protocol ByteStream: AnyObject {
    func write(_ data: Data) throws
    /// Blocks until exactly `count` bytes have arrived.
    func read(exactly count: Int) throws -> Data
    func close()
    /// Longest wait for data in `read`; `nil` waits forever.
    var readTimeout: TimeInterval? { get set }
}

/// A connected socket (here: the usbmuxd Unix socket).
public final class POSIXSocketStream: ByteStream, @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var isClosed = false
    public var readTimeout: TimeInterval?

    public init(fd: Int32, readTimeout: TimeInterval? = 60) {
        self.fd = fd
        self.readTimeout = readTimeout
        #if canImport(Darwin)
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    deinit { close() }

    /// Connects to a Unix-domain socket such as /var/run/usbmuxd.
    public static func connectUnix(path: String, readTimeout: TimeInterval? = 60) throws -> POSIXSocketStream {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else {
            throw IOSDeviceError.usbmuxUnavailable(String(cString: strerror(errno)))
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        #if canImport(Darwin)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        let bytes = Array(path.utf8)
        guard bytes.count < capacity else {
            _ = Glue.close(fd)
            throw IOSDeviceError.usbmuxUnavailable("socket path too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in bytes.enumerated() { raw[i] = byte }
            raw[bytes.count] = 0
        }
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else {
            let message = String(cString: strerror(errno))
            _ = Glue.close(fd)
            throw IOSDeviceError.usbmuxUnavailable("\(path): \(message)")
        }
        return POSIXSocketStream(fd: fd, readTimeout: readTimeout)
    }

    public func write(_ data: Data) throws {
        var offset = 0
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            while offset < raw.count {
                if closed { throw IOSDeviceError.connectionClosed }
                #if canImport(Darwin)
                let sent = send(fd, base + offset, raw.count - offset, 0)
                #else
                let sent = send(fd, base + offset, raw.count - offset, Int32(MSG_NOSIGNAL))
                #endif
                if sent < 0 {
                    if errno == EINTR { continue }
                    throw IOSDeviceError.connectionClosed
                }
                offset += sent
            }
        }
    }

    public func read(exactly count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            if closed { throw IOSDeviceError.connectionClosed }
            if let timeout = readTimeout {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, Int32(max(1, min(timeout * 1000, Double(Int32.max)))))
                if ready == 0 { throw IOSDeviceError.timeout }
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw IOSDeviceError.connectionClosed
                }
            }
            let n = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress! + received, count - received, 0)
            }
            if n == 0 { throw IOSDeviceError.connectionClosed }
            if n < 0 {
                if errno == EINTR { continue }
                throw IOSDeviceError.connectionClosed
            }
            received += n
        }
        return Data(buffer)
    }

    private var closed: Bool {
        lock.lock(); defer { lock.unlock() }
        return isClosed
    }

    /// Safe to call from another thread to unblock a pending read.
    public func close() {
        lock.lock()
        let wasClosed = isClosed
        isClosed = true
        lock.unlock()
        guard !wasClosed else { return }
        #if canImport(Darwin)
        _ = shutdown(fd, SHUT_RDWR)
        #else
        _ = shutdown(fd, Int32(SHUT_RDWR))
        #endif
        _ = Glue.close(fd)
    }
}

/// `close` is shadowed inside the stream class.
private enum Glue {
    static func close(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.close(fd)
        #else
        return Glibc.close(fd)
        #endif
    }
}

/// Messages framed as a 4-byte big-endian length followed by a property list. lockdownd and
/// installation_proxy both use this.
public final class PlistStreamConnection {
    public private(set) var stream: ByteStream
    /// Biggest message accepted (a full app list with sizes is a few MB).
    public var maximumMessageSize = 64 << 20

    public init(stream: ByteStream) {
        self.stream = stream
    }

    /// Swaps the underlying stream, for example after starting TLS on it.
    public func replaceStream(_ stream: ByteStream) {
        self.stream = stream
    }

    public static func frame(_ message: [String: Any]) throws -> Data {
        let body = try Plist.encode(message)
        var data = Data()
        data.appendBE(UInt32(body.count))
        data.append(body)
        return data
    }

    public func send(_ message: [String: Any]) throws {
        try stream.write(Self.frame(message))
    }

    public func receive() throws -> [String: Any] {
        let header = try stream.read(exactly: 4)
        let length = Int(header.readBE(UInt32.self, at: 0))
        guard length > 0, length <= maximumMessageSize else {
            throw IOSDeviceError.protocolError("message length \(length)")
        }
        return try Plist.decodeDictionary(stream.read(exactly: length))
    }

    public func close() { stream.close() }
}
