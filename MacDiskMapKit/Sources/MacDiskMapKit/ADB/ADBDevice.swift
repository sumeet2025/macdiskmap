import Foundation

/// Signs ADB auth tokens with this Mac's RSA key.
public protocol ADBSigner: AnyObject {
    /// The key in Android's format: base64 of the 524-byte RSAPublicKey struct, a space, and a name.
    var androidPublicKey: String { get }
    /// RSA PKCS#1 v1.5 signature of the 20-byte token, treated as a SHA-1 digest.
    func sign(token: [UInt8]) throws -> [UInt8]
}

/// Runs shell commands on a phone and returns their output.
public protocol ADBShell: AnyObject {
    func shell(_ command: String, timeout: TimeInterval) throws -> String
}

/// A minimal ADB host speaking directly to the phone's ADB USB interface: connect, authenticate,
/// and run `shell:` commands one at a time. No adb binary or server is involved.
///
/// Not thread-safe; use from one thread or serial queue.
public final class ADBDevice: ADBShell {
    public let transport: MTPTransport
    /// What the phone said about itself in its CNXN banner, e.g. ["ro.product.model": "Redmi Note 9S"].
    public private(set) var deviceProperties: [String: String] = [:]
    public private(set) var deviceMaxPayload: UInt32 = 4096
    public private(set) var isConnected = false

    private var pending: [UInt8] = []
    private var nextLocalID: UInt32 = 1
    static let readChunk = 64 * 1024

    public init(transport: MTPTransport) {
        self.transport = transport
    }

    // MARK: Connecting

    /// Connects and authenticates. If the phone doesn't know this Mac's key yet, sends the public key,
    /// calls `onAwaitingApproval` and waits up to `approvalTimeout` for the user to tap Allow.
    public func connect(signer: ADBSigner, approvalTimeout: TimeInterval = 90, replyTimeout: TimeInterval = 5,
                        isCancelled: () -> Bool = { false }, onAwaitingApproval: () -> Void = {}) throws {
        try send(ADBMessage(.connect, ADBMessage.version, ADBMessage.maxPayload, payload: Array("host::\0".utf8)))
        var sentSignature = false
        var sentKey = false
        var approvalDeadline: Date?
        var unrelated = 0

        while true {
            if isCancelled() { throw CancellationError() }
            let message: ADBMessage
            do {
                message = try readMessage(timeout: approvalDeadline == nil ? replyTimeout : 1)
            } catch ADBError.timeout {
                if let deadline = approvalDeadline, Date() < deadline { continue }
                throw sentKey ? ADBError.unauthorized : ADBError.timeout
            }
            switch message.knownCommand {
            case .connect?:
                deviceMaxPayload = max(1024, message.arg1)
                deviceProperties = Self.parseBanner(message.payloadString)
                isConnected = true
                return
            case .auth? where message.arg0 == ADBMessage.AuthType.token:
                guard !message.payload.isEmpty else {
                    throw ADBError.protocolError("empty auth token")
                }
                if !sentSignature {
                    sentSignature = true
                    let signature = try signer.sign(token: message.payload)
                    try send(ADBMessage(.auth, ADBMessage.AuthType.signature, 0, payload: signature))
                } else if !sentKey {
                    // The phone doesn't know this key yet: offer it, which shows "Allow USB debugging?".
                    sentKey = true
                    try send(ADBMessage(.auth, ADBMessage.AuthType.rsaPublicKey, 0,
                                        payload: Array(signer.androidPublicKey.utf8) + [0]))
                    approvalDeadline = Date().addingTimeInterval(approvalTimeout)
                    onAwaitingApproval()
                } else {
                    throw ADBError.unauthorized
                }
            case .startTLS?:
                throw ADBError.protocolError("the phone asked for TLS, which is only used for wireless debugging")
            default:
                unrelated += 1
                if unrelated > 16 { throw ADBError.protocolError("no connection reply") }
            }
        }
    }

    /// "device::ro.product.name=joyeuse;ro.product.model=Redmi Note 9S;ro.product.device=joyeuse;features=..."
    static func parseBanner(_ banner: String) -> [String: String] {
        guard let range = banner.range(of: "::") else { return [:] }
        var result: [String: String] = ["state": String(banner[..<range.lowerBound])]
        for item in banner[range.upperBound...].split(separator: ";") {
            let parts = item.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { result[String(parts[0])] = String(parts[1]) }
        }
        return result
    }

    // MARK: Shell

    /// Runs `command` with the phone's shell and returns everything it printed (stdout and stderr
    /// interleaved, as the legacy shell service sends them).
    public func shell(_ command: String, timeout: TimeInterval = 30) throws -> String {
        guard isConnected else { throw ADBError.disconnected }
        let localID = nextLocalID
        nextLocalID &+= 1
        if nextLocalID == 0 { nextLocalID = 1 }
        try send(ADBMessage(.open, localID, 0, payload: Array("shell:\(command)\0".utf8)))

        var remoteID: UInt32?
        var output: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw ADBError.timeout }
            let message = try readMessage(timeout: min(remaining, 15))
            guard message.arg1 == localID else { continue } // not for this stream
            switch message.knownCommand {
            case .okay?:
                remoteID = message.arg0
            case .write?:
                output.append(contentsOf: message.payload)
                guard output.count <= 64 * 1024 * 1024 else { throw ADBError.protocolError("command output too large") }
                try send(ADBMessage(.okay, localID, message.arg0))
            case .close?:
                if let remoteID {
                    try? send(ADBMessage(.close, localID, remoteID))
                } else if output.isEmpty {
                    throw ADBError.commandFailed("the phone refused to start “\(command)”")
                }
                return String(decoding: output, as: UTF8.self)
            default:
                continue
            }
        }
    }

    public func close() {
        isConnected = false
        transport.close()
    }

    // MARK: Packets

    func send(_ message: ADBMessage) throws {
        do {
            // Header and payload go in separate transfers, as adbd expects over USB.
            try transport.write(message.encodedHeader(), timeout: 5)
            if !message.payload.isEmpty {
                try transport.write(message.payload, timeout: 5)
            }
        } catch {
            throw Self.map(error)
        }
    }

    func readMessage(timeout: TimeInterval) throws -> ADBMessage {
        try fill(ADBMessage.headerSize, timeout: timeout)
        let header = try ADBMessage.decodeHeader(pending[0..<ADBMessage.headerSize])
        let total = ADBMessage.headerSize + Int(header.dataLength)
        try fill(total, timeout: max(timeout, 5))
        let payload = Array(pending[ADBMessage.headerSize..<total])
        pending.removeFirst(total)
        return ADBMessage(rawCommand: header.command, header.arg0, header.arg1, payload: payload)
    }

    private func fill(_ count: Int, timeout: TimeInterval) throws {
        var emptyReads = 0
        while pending.count < count {
            let chunk: [UInt8]
            do {
                chunk = try transport.read(maxLength: Self.readChunk, timeout: timeout)
            } catch {
                throw Self.map(error)
            }
            if chunk.isEmpty {
                // Zero-length packets end transfers that are a multiple of the packet size.
                emptyReads += 1
                if emptyReads > 8 { throw ADBError.protocolError("no data") }
                continue
            }
            pending.append(contentsOf: chunk)
        }
    }

    static func map(_ error: Error) -> Error {
        switch error {
        case MTPError.timeout: return ADBError.timeout
        case MTPError.deviceDisconnected, MTPError.notConnected: return ADBError.disconnected
        case MTPError.deviceBusy(let owner): return ADBError.busy(owner: owner)
        case MTPError.deviceHeldByDriver(let owner): return ADBError.busy(owner: owner)
        default: return error
        }
    }
}
