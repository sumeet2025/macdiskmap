import XCTest
@testable import MacDiskMapKit

/// An in-memory adbd: answers CNXN/AUTH/OPEN like a phone and records what the host sent.
final class FakeADBD: MTPTransport {
    enum KeyState { case known, unknownAccepts, unknownIgnored }
    var keyState: KeyState
    var outputs: [String: [String]] = [:] // shell command -> WRTE chunks
    var refused: Set<String> = []
    var requireAuth = true
    private(set) var received: [ADBMessage] = []
    private(set) var rawWrites: [[UInt8]] = []
    private(set) var closed = false
    private var inbound: [UInt8] = []
    private var transfers: [[UInt8]] = []
    private var streams: [UInt32: (remote: UInt32, chunks: [String])] = [:]
    private var nextRemote: UInt32 = 100
    private var token: [UInt8] = Array(0..<20)
    private var pendingApproval = false

    init(keyState: KeyState = .known) { self.keyState = keyState }

    static func expectedSignature(_ token: [UInt8]) -> [UInt8] { token.reversed() + [0xAA] }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        guard !closed else { throw MTPError.deviceDisconnected }
        rawWrites.append(bytes)
        inbound += bytes
        while inbound.count >= 24 {
            let header = try ADBMessage.decodeHeader(inbound[0..<24])
            let total = 24 + Int(header.dataLength)
            guard inbound.count >= total else { break }
            let payload = Array(inbound[24..<total])
            XCTAssertEqual(header.dataCheck, ADBMessage.checksum(payload))
            inbound.removeFirst(total)
            handle(ADBMessage(rawCommand: header.command, header.arg0, header.arg1, payload: payload))
        }
    }

    func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        guard !closed else { throw MTPError.deviceDisconnected }
        if pendingApproval, keyState == .unknownAccepts {
            pendingApproval = false
            enqueue(connectReply())
        }
        guard !transfers.isEmpty else { throw MTPError.timeout }
        let next = transfers.removeFirst()
        precondition(next.count <= maxLength)
        return next
    }

    func close() { closed = true }

    private func enqueue(_ message: ADBMessage) {
        transfers.append(message.encodedHeader())
        if !message.payload.isEmpty { transfers.append(message.payload) }
    }

    private func connectReply() -> ADBMessage {
        ADBMessage(.connect, ADBMessage.version, 1024 * 1024,
                   payload: Array("device::ro.product.name=joyeuse;ro.product.model=Redmi Note 9S;ro.product.device=joyeuse;features=shell_v2,cmd".utf8))
    }

    private func handle(_ message: ADBMessage) {
        received.append(message)
        switch message.knownCommand {
        case .connect?:
            if requireAuth { enqueue(ADBMessage(.auth, ADBMessage.AuthType.token, 0, payload: token)) } else { enqueue(connectReply()) }
        case .auth? where message.arg0 == ADBMessage.AuthType.signature:
            if keyState == .known && message.payload == Self.expectedSignature(token) {
                enqueue(connectReply())
            } else {
                token = token.map { $0 &+ 1 }
                enqueue(ADBMessage(.auth, ADBMessage.AuthType.token, 0, payload: token))
            }
        case .auth? where message.arg0 == ADBMessage.AuthType.rsaPublicKey:
            pendingApproval = true
        case .open?:
            let command = String(message.payloadString.dropFirst("shell:".count))
            if refused.contains(command) || !message.payloadString.hasPrefix("shell:") {
                enqueue(ADBMessage(.close, 0, message.arg0))
                return
            }
            let remote = nextRemote
            nextRemote += 1
            streams[message.arg0] = (remote, outputs[command] ?? [""])
            enqueue(ADBMessage(.okay, remote, message.arg0))
            sendNext(local: message.arg0)
        case .okay?:
            sendNext(local: message.arg0)
        case .close?:
            break
        default:
            break
        }
    }

    /// One WRTE at a time; the next waits for the host's OKAY, as adbd does.
    private func sendNext(local: UInt32) {
        guard var stream = streams[local] else { return }
        if stream.chunks.isEmpty {
            enqueue(ADBMessage(.close, stream.remote, local))
            streams[local] = nil
            return
        }
        let chunk = stream.chunks.removeFirst()
        streams[local] = stream
        enqueue(ADBMessage(.write, stream.remote, local, payload: Array(chunk.utf8)))
    }
}

final class FakeSigner: ADBSigner {
    let androidPublicKey = "QUJD test@MacDiskMap"
    private(set) var signed = 0
    func sign(token: [UInt8]) throws -> [UInt8] { signed += 1; return FakeADBD.expectedSignature(token) }
}

final class ADBProtocolTests: XCTestCase {
    func testHeaderEncoding() throws {
        let message = ADBMessage(.connect, ADBMessage.version, ADBMessage.maxPayload, payload: Array("host::\0".utf8))
        let header = message.encodedHeader()
        XCTAssertEqual(header.count, 24)
        XCTAssertEqual(Array(header[0..<4]), Array("CNXN".utf8))
        XCTAssertEqual(Array(header[4..<8]), [0x01, 0x00, 0x00, 0x01])
        XCTAssertEqual(Array(header[12..<16]), [7, 0, 0, 0])
        let decoded = try ADBMessage.decodeHeader(header[...])
        XCTAssertEqual(decoded.command, ADBMessage.Command.connect.rawValue)
        XCTAssertEqual(decoded.dataCheck, ADBMessage.checksum(Array("host::\0".utf8)))
        XCTAssertEqual(ADBMessage.name(decoded.command), "CNXN")

        var corrupt = header
        corrupt[20] ^= 0xFF
        XCTAssertThrowsError(try ADBMessage.decodeHeader(corrupt[...]))
    }

    func testConnectWithKnownKeyAndRunShell() throws {
        let adbd = FakeADBD(keyState: .known)
        adbd.outputs["echo hi"] = ["hel", "lo\n"]
        let device = ADBDevice(transport: adbd)
        let signer = FakeSigner()
        var prompted = false
        try device.connect(signer: signer, onAwaitingApproval: { prompted = true })
        XCTAssertFalse(prompted)
        XCTAssertEqual(signer.signed, 1)
        XCTAssertEqual(device.deviceProperties["ro.product.model"], "Redmi Note 9S")
        XCTAssertEqual(device.deviceProperties["state"], "device")
        XCTAssertEqual(device.deviceMaxPayload, 1024 * 1024)

        XCTAssertEqual(try device.shell("echo hi"), "hello\n")
        // Header and payload are separate USB transfers.
        XCTAssertTrue(adbd.rawWrites.contains { $0.count == 24 })
        XCTAssertTrue(adbd.rawWrites.contains { $0 == Array("shell:echo hi\0".utf8) })
        // The host acknowledged both WRTEs and closed its end.
        let okays = adbd.received.filter { $0.knownCommand == .okay }
        XCTAssertEqual(okays.count, 2)
        XCTAssertEqual(adbd.received.last?.knownCommand, .close)

        // A second command uses a new stream id.
        adbd.outputs["true"] = []
        XCTAssertEqual(try device.shell("true"), "")
        let opens = adbd.received.filter { $0.knownCommand == .open }.map(\.arg0)
        XCTAssertEqual(opens, [1, 2])
        device.close()
        XCTAssertTrue(adbd.closed)
    }

    func testUnknownKeyShowsPromptThenConnects() throws {
        let adbd = FakeADBD(keyState: .unknownAccepts)
        let device = ADBDevice(transport: adbd)
        var prompted = 0
        try device.connect(signer: FakeSigner(), approvalTimeout: 5, onAwaitingApproval: { prompted += 1 })
        XCTAssertEqual(prompted, 1)
        let keyMessage = adbd.received.first { $0.knownCommand == .auth && $0.arg0 == ADBMessage.AuthType.rsaPublicKey }
        XCTAssertEqual(keyMessage?.payload, Array("QUJD test@MacDiskMap".utf8) + [0])
        XCTAssertTrue(device.isConnected)
    }

    func testIgnoredPromptIsUnauthorized() {
        let adbd = FakeADBD(keyState: .unknownIgnored)
        let device = ADBDevice(transport: adbd)
        XCTAssertThrowsError(try device.connect(signer: FakeSigner(), approvalTimeout: 0.2)) { error in
            XCTAssertEqual(error as? ADBError, .unauthorized)
        }
    }

    func testCancelWhileWaitingForApproval() {
        let adbd = FakeADBD(keyState: .unknownIgnored)
        let device = ADBDevice(transport: adbd)
        var waiting = false
        XCTAssertThrowsError(try device.connect(signer: FakeSigner(), approvalTimeout: 30,
                                                isCancelled: { waiting },
                                                onAwaitingApproval: { waiting = true })) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testNoAuthDevice() throws {
        let adbd = FakeADBD()
        adbd.requireAuth = false
        let device = ADBDevice(transport: adbd)
        let signer = FakeSigner()
        try device.connect(signer: signer)
        XCTAssertEqual(signer.signed, 0)
    }

    func testRefusedCommand() throws {
        let adbd = FakeADBD()
        adbd.refused = ["dumpsys diskstats"]
        let device = ADBDevice(transport: adbd)
        try device.connect(signer: FakeSigner())
        XCTAssertThrowsError(try device.shell("dumpsys diskstats")) { error in
            guard case .commandFailed? = error as? ADBError else { return XCTFail("\(error)") }
        }
    }

    func testSilentPhoneTimesOut() {
        final class Silent: MTPTransport {
            func write(_ bytes: [UInt8], timeout: TimeInterval) throws {}
            func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] { throw MTPError.timeout }
            func close() {}
        }
        XCTAssertThrowsError(try ADBDevice(transport: Silent()).connect(signer: FakeSigner())) { error in
            XCTAssertEqual(error as? ADBError, .timeout)
        }
        XCTAssertThrowsError(try ADBDevice(transport: Silent()).shell("ls")) { error in
            XCTAssertEqual(error as? ADBError, .disconnected)
        }
    }

    func testMessagesSplitAcrossReadsAndZeroLengthPackets() throws {
        /// Replays canned device transfers, chopped into small pieces with empty reads between.
        final class Chopped: MTPTransport {
            var chunks: [[UInt8]]
            init(_ messages: [ADBMessage]) {
                var bytes: [UInt8] = []
                for m in messages { bytes += m.encodedHeader() + m.payload }
                chunks = []
                var i = 0
                while i < bytes.count {
                    chunks.append(Array(bytes[i..<min(bytes.count, i + 7)]))
                    chunks.append([])
                    i += 7
                }
            }
            func write(_ bytes: [UInt8], timeout: TimeInterval) throws {}
            func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
                guard !chunks.isEmpty else { throw MTPError.timeout }
                return chunks.removeFirst()
            }
            func close() {}
        }
        let transport = Chopped([
            ADBMessage(.connect, ADBMessage.version, 4096, payload: Array("device::ro.product.model=X;".utf8)),
            ADBMessage(.okay, 9, 1),
            ADBMessage(.write, 9, 1, payload: Array("abc".utf8)),
            ADBMessage(.write, 77, 55, payload: Array("other stream".utf8)),
            ADBMessage(.close, 9, 1),
        ])
        let device = ADBDevice(transport: transport)
        try device.connect(signer: FakeSigner())
        XCTAssertEqual(device.deviceProperties["ro.product.model"], "X")
        XCTAssertEqual(try device.shell("x"), "abc")
    }

    func testBannerParsing() {
        let props = ADBDevice.parseBanner("device::ro.product.name=a;ro.product.model=Pixel 8;features=cmd,shell_v2")
        XCTAssertEqual(props["ro.product.model"], "Pixel 8")
        XCTAssertEqual(props["features"], "cmd,shell_v2")
        XCTAssertEqual(ADBDevice.parseBanner("garbage"), [:])
    }
}

final class ADBKeyTests: XCTestCase {
    /// PKCS#1 RSAPublicKey of a throwaway 2048-bit test key made with openssl.
    static let publicKeyDER = "3082010a0282010100b1ef0e055454072b49d1d0de65a47976f420a06a2c1b2370ba7a41e13f2edb89f129dfaca0d767fe3f8cc2a1f971290b533e180b332474def5d67de8de8fdcbb7892b26a171b97176540b0bff4c8f9ebe85d5bfc71d224ba04ca475a5b03ad8a6af0597d48ecd2961a71b48c6de2751dc055e8f0d0ef5f31963aab7a111775a79600bb17b8dbabcffff39a76ce53673b6fae72b6a1165009d0acf0b74c6a80cf20ef6d748460c59e0ef2ae906cacf55f91022b68f4afcb819e1576430f28c8589caa6456fe92df356effbcab102b6dd2d08aba4897bf0100b5790d78f5271fd7c7300a9752e5809847ee85964a750cf35d2c2e2c32eaf6bb4b46da03f66df9170203010001"
    /// The same key in adbd's format, computed independently in Python.
    static let expectedAndroidKey = "QAAAAFkxAeIX+W32A9pGS7v26jIsLixd8wx1SpaF7keYgOVSlwowx9cfJ/V4DXm1AAG/l0i6itDSbSsQq7z/bjXfkv5WZKqcWMgoD0N2FZ6By6/0aCsCkV/1rGyQrvIOnsVghHRt7yDPgGpMt/Cs0AlQFqG2cq5vO2dTznaa8//Pq9u4F7sAlqd1FxF6qzqWMV/v0PDoVcAddeJtjLRxGpbS7Eh9WfBqiq0DW1pHygS6JNJx/Ftd6Ov5yPS/sEBlF5cbF2qykni73I/e6H3W9d50JDMLGD5TCylx+aHCjD/+Z9egrN8p8YnbLj/hQXq6cCMbLGqgIPR2eaRl3tDRSSsHVFQFDu+xvntMC/NR/vYKuQJW7dYLikb11Mj682Evd+FmHsPpabTYjWQ6r3rDXu0IhKmciEW7p3WqEfC792fjZaYXT6pLc6H9PZJIpyD5COw9GX6XVt7+FoFhngGt07U0nXAUAp9uCmC3qt7Ra2lZtBoKoh6rkxZGZFIb/Ljxs5z+Fjx3+AormMDBFL8k7waLXiRvo1mjp9rE980XswVDQgGCtcvoyEfPtaREa3gPGgQcfH7eJLESBBmZNwpACqBzIVois1YbR7mOFqRHnJSzNO6ZGPII11eyxzb2EtAsG+Nnd/e8rqPI/oDoVMTgOSEgRBoVwzH8UaWK5x8QEYZCOCuz+TF7SAEAAQA="

    func testParsesPKCS1AndEncodesAndroidKey() throws {
        let der = MTPFixtures.bytes(Self.publicKeyDER)
        let (modulus, exponent) = try ADBPublicKeyEncoder.parsePKCS1PublicKey(der)
        XCTAssertEqual(exponent, 65537)
        XCTAssertEqual(modulus.drop { $0 == 0 }.count, 256)
        let encoded = try ADBPublicKeyEncoder.androidKeyBytes(modulus: modulus, exponent: exponent)
        XCTAssertEqual(encoded.count, 524)
        XCTAssertEqual(Data(encoded).base64EncodedString(), Self.expectedAndroidKey)
        let text = try ADBPublicKeyEncoder.androidPublicKeyString(modulus: modulus, exponent: exponent, label: "me@MacDiskMap")
        XCTAssertEqual(text, Self.expectedAndroidKey + " me@MacDiskMap")
    }

    func testRejectsWrongKeys() {
        XCTAssertThrowsError(try ADBPublicKeyEncoder.androidKeyBytes(modulus: [UInt8](repeating: 0xFF, count: 128), exponent: 65537))
        XCTAssertThrowsError(try ADBPublicKeyEncoder.parsePKCS1PublicKey([0x30, 0x05, 0x02]))
        XCTAssertThrowsError(try ADBPublicKeyEncoder.parsePKCS1PublicKey([]))
        var even = [UInt8](repeating: 0xFF, count: 256)
        even[255] = 0xFE
        XCTAssertThrowsError(try ADBPublicKeyEncoder.androidKeyBytes(modulus: even, exponent: 3))
    }
}
