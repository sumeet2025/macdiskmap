import Foundation

#if os(macOS)
import Security

/// TLS for lockdownd sessions and SSL services.
///
/// lockdownd starts in plain text (QueryType, StartSession) and switches the same connection to
/// TLS when StartSession says EnableSessionSSL. Network.framework can only start TLS when it opens
/// a connection, so it can't take over an established usbmuxd tunnel; Secure Transport's custom
/// I/O callbacks can, which is why this uses it (deprecated, but still shipped in macOS). The
/// client identity is the pair record's host certificate and key, imported into a throwaway
/// keychain in the temporary folder that is never added to the keychain search list.
public enum IOSPlatformTLS {
    public static let upgrader: IOSTLSUpgrader? = { stream, record in
        let identity = try IOSIdentityStore.shared.identity(for: record)
        return try SecureTransportStream(over: stream, identity: identity)
    }
}

final class IOSIdentityStore: @unchecked Sendable {
    static let shared = IOSIdentityStore()

    private let lock = NSLock()
    private var identities: [String: SecIdentity] = [:]
    private var keychain: SecKeychain?
    private let password = UUID().uuidString

    func identity(for record: PairRecord) throws -> SecIdentity {
        lock.lock(); defer { lock.unlock() }
        let keychain = try openKeychain()
        _ = password.withCString { SecKeychainUnlock(keychain, UInt32(strlen($0)), $0, true) }
        let cacheKey = record.hostID + ":" + String(record.hostCertificate.hashValue)
        if let identity = identities[cacheKey] { return identity }

        guard let der = PEM.der(from: record.hostCertificate),
              let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw IOSDeviceError.tls("the pairing certificate couldn't be read")
        }
        try importPEM(record.hostCertificate, into: keychain, what: "certificate")
        try importPEM(record.hostPrivateKey, into: keychain, what: "key")
        var identity: SecIdentity?
        let status = SecIdentityCreateWithCertificate(keychain, certificate, &identity)
        guard status == errSecSuccess, let identity else {
            throw IOSDeviceError.tls("the pairing key couldn't be used (\(status))")
        }
        identities[cacheKey] = identity
        return identity
    }

    private func importPEM(_ pem: Data, into keychain: SecKeychain, what: String) throws {
        var format = SecExternalFormat.formatUnknown
        var itemType = SecExternalItemType.itemTypeUnknown
        var parameters = SecItemImportExportKeyParameters()
        parameters.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
        var items: CFArray?
        let status = SecItemImport(pem as CFData, ".pem" as CFString, &format, &itemType, [], &parameters, keychain, &items)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw IOSDeviceError.tls("the pairing \(what) couldn't be imported (\(status))")
        }
    }

    private func openKeychain() throws -> SecKeychain {
        if let keychain { return keychain }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacDiskMap-iOS", isDirectory: true)
        // Remove keychains left by earlier runs.
        if let leftovers = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in leftovers {
                let path = directory.appendingPathComponent(name).path
                var old: SecKeychain?
                if SecKeychainOpen(path, &old) == errSecSuccess, let old { _ = SecKeychainDelete(old) }
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("pairing-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8)).keychain").path
        var created: SecKeychain?
        let status = password.withCString { SecKeychainCreate(path, UInt32(strlen($0)), $0, false, nil, &created) }
        guard status == errSecSuccess, let created else {
            throw IOSDeviceError.tls("couldn't create a temporary keychain (\(status))")
        }
        // Keep it out of the user's keychain search list.
        var list: CFArray?
        if SecKeychainCopySearchList(&list) == errSecSuccess, let current = list as? [SecKeychain] {
            let filtered = current.filter { !CFEqual($0, created) }
            if filtered.count != current.count { _ = SecKeychainSetSearchList(filtered as CFArray) }
        }
        keychain = created
        return created
    }
}

/// TLS client over any `ByteStream`, using Secure Transport with custom read/write callbacks.
final class SecureTransportStream: ByteStream {
    private let inner: ByteStream
    private var context: SSLContext?
    private var isClosed = false
    /// What the underlying stream threw, so a timeout isn't reported as a closed connection.
    private var ioError: Error?

    var readTimeout: TimeInterval? {
        get { inner.readTimeout }
        set { inner.readTimeout = newValue }
    }

    init(over inner: ByteStream, identity: SecIdentity) throws {
        self.inner = inner
        guard let context = SSLCreateContext(kCFAllocatorDefault, .clientSide, .streamType) else {
            throw IOSDeviceError.tls("couldn't create a TLS context")
        }
        self.context = context
        var status = SSLSetIOFuncs(context, secureTransportRead, secureTransportWrite)
        guard status == noErr else { throw IOSDeviceError.tls("SSLSetIOFuncs \(status)") }
        status = SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque())
        guard status == noErr else { throw IOSDeviceError.tls("SSLSetConnection \(status)") }
        // The device's certificate is signed by the pairing's own root, not a public CA: stop
        // after the server certificate arrives and continue without checking it against the system.
        _ = SSLSetSessionOption(context, .breakOnServerAuth, true)
        _ = SSLSetProtocolVersionMin(context, .tlsProtocol1)
        _ = SSLSetProtocolVersionMax(context, .tlsProtocol12)
        status = SSLSetCertificate(context, [identity] as CFArray)
        guard status == noErr else { throw IOSDeviceError.tls("SSLSetCertificate \(status)") }

        repeat {
            status = SSLHandshake(context)
        } while status == OSStatus(-9841) /* errSSLPeerAuthCompleted (errSSLServerAuthCompleted macro is not imported into Swift) */ || status == OSStatus(errSSLWouldBlock)
        guard status == noErr else {
            if let ioError = ioError as? IOSDeviceError, ioError == .timeout || ioError == .connectionClosed {
                // The device went quiet or hung up mid-handshake: say so rather than a bare status.
                throw IOSDeviceError.tls("handshake failed (\(status)): \(ioError.localizedDescription)")
            }
            throw IOSDeviceError.tls("handshake failed (\(status))")
        }
    }

    fileprivate func rawRead(_ buffer: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        let wanted = length.pointee
        guard wanted > 0 else { return noErr }
        do {
            let data = try inner.read(exactly: wanted)
            data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
            length.pointee = data.count
            return noErr
        } catch {
            ioError = error
            length.pointee = 0
            return OSStatus(errSSLClosedAbort)
        }
    }

    fileprivate func rawWrite(_ buffer: UnsafeRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        do {
            try inner.write(Data(bytes: buffer, count: length.pointee))
            return noErr
        } catch {
            ioError = error
            length.pointee = 0
            return OSStatus(errSSLClosedAbort)
        }
    }

    func write(_ data: Data) throws {
        guard let context, !isClosed else { throw IOSDeviceError.connectionClosed }
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            var processed = 0
            let status = bytes.withUnsafeBytes { raw in
                SSLWrite(context, raw.baseAddress! + offset, bytes.count - offset, &processed)
            }
            offset += processed
            if status != noErr && status != OSStatus(errSSLWouldBlock) { throw takeIOError() }
        }
    }

    func read(exactly count: Int) throws -> Data {
        guard let context, !isClosed else { throw IOSDeviceError.connectionClosed }
        var out = Data()
        out.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: max(1, min(count, 1 << 16)))
        while out.count < count {
            var processed = 0
            let want = min(buffer.count, count - out.count)
            let status = buffer.withUnsafeMutableBytes { raw in
                SSLRead(context, raw.baseAddress!, want, &processed)
            }
            if processed > 0 { out.append(contentsOf: buffer[0..<processed]) }
            if status == noErr || status == OSStatus(errSSLWouldBlock) { continue }
            if processed == 0 { throw takeIOError() }
        }
        return out
    }

    /// The underlying stream's error (a timeout stays a timeout), else "connection closed".
    private func takeIOError() -> Error {
        defer { ioError = nil }
        return ioError ?? IOSDeviceError.connectionClosed
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        if let context { _ = SSLClose(context) }
        inner.close()
    }
}

private func secureTransportRead(_ connection: SSLConnectionRef, _ data: UnsafeMutableRawPointer,
                                 _ length: UnsafeMutablePointer<Int>) -> OSStatus {
    Unmanaged<SecureTransportStream>.fromOpaque(connection).takeUnretainedValue().rawRead(data, length)
}

private func secureTransportWrite(_ connection: SSLConnectionRef, _ data: UnsafeRawPointer,
                                  _ length: UnsafeMutablePointer<Int>) -> OSStatus {
    Unmanaged<SecureTransportStream>.fromOpaque(connection).takeUnretainedValue().rawWrite(data, length)
}

#else

/// No TLS on Linux: the protocol code is tested there with a pass-through upgrader.
public enum IOSPlatformTLS {
    public static let upgrader: IOSTLSUpgrader? = nil
}

#endif
