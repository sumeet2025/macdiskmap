#if canImport(IOUSBHost)
import Foundation
import IOKit
import IOUSBHost

/// IOReturn values used below (the C macros aren't imported into Swift).
enum IOReturnCode {
    static let noDevice: UInt32 = 0xE000_02C0
    static let exclusiveAccess: UInt32 = 0xE000_02C5
    static let notPermitted: UInt32 = 0xE000_02E2
    static let aborted: UInt32 = 0xE000_02EB
    static let notResponding: UInt32 = 0xE000_02ED
    static let timeout: UInt32 = 0xE000_02D6
    static let offline: UInt32 = 0xE000_02DE

    /// IOUSBHost reports IOReturn as an NSError code; normalise the sign.
    static func code(of error: Error) -> UInt32 {
        UInt32(truncatingIfNeeded: (error as NSError).code)
    }
}

/// MTP over the bulk pipes of one USB interface, using IOUSBHost (no kernel extension, no libusb).
///
/// Not thread-safe: `MTPConnection` drives it from a single serial queue.
public final class IOUSBHostMTPTransport: MTPTransport {
    public let endpoints: MTPEndpoints
    private let interface: IOUSBHostInterface
    private let bulkIn: IOUSBHostPipe
    private let bulkOut: IOUSBHostPipe
    /// Copied so the device sees the whole interface claimed; events aren't needed for a read-only scan.
    private let interruptIn: IOUSBHostPipe?
    private let closeLock = NSLock()
    private var isClosed = false

    /// Larger writes are split; MTP commands are tiny, this is just a safety bound.
    static let maxWriteChunk = 1 << 20
    private static let ioQueue = DispatchQueue(label: "MacDiskMap.USB.interface")

    /// Opens the bulk interface with the given IORegistry entry ID (from `USBPhoneDirectory`): the MTP
    /// interface, or the ADB interface (`busy` then supplies ADB's "in use" error).
    public static func open(interfaceRegistryID: UInt64,
                            busy: (String?) -> Error = { MTPError.deviceBusy(owner: $0) }) throws -> IOUSBHostMTPTransport {
        guard let matching = IORegistryEntryIDMatching(interfaceRegistryID) else { throw MTPError.deviceDisconnected }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching) // consumes `matching`
        guard service != 0 else { throw MTPError.deviceDisconnected }
        defer { IOObjectRelease(service) }

        let number = UInt8(truncatingIfNeeded: USBRegistry.int(service, "bInterfaceNumber") ?? 0)
        let alternate = UInt8(truncatingIfNeeded: USBRegistry.int(service, "bAlternateSetting") ?? 0)
        let interface = try openInterface(service, busy: busy)
        do {
            return try IOUSBHostMTPTransport(interface: interface, number: number, alternate: alternate)
        } catch {
            interface.destroy()
            throw error
        }
    }

    private static func openInterface(_ service: io_service_t, busy: (String?) -> Error) throws -> IOUSBHostInterface {
        do {
            return try IOUSBHostInterface(__ioService: service, options: [], queue: ioQueue, interestHandler: nil)
        } catch {
            let code = IOReturnCode.code(of: error)
            let owner = USBRegistry.exclusiveOwner(of: service)
            guard let holder = USBInterfaceOwner.holder(openErrorCode: code, exclusiveOwner: owner) else {
                throw MTPError.transport("Couldn't open the phone's USB interface: \(error.localizedDescription)")
            }
            if case .driver(let name) = holder {
                throw MTPError.deviceHeldByDriver(owner: name)
            }
            // macOS's own camera daemon claims still-image interfaces and gives them up when asked.
            // Never seize from another app (Android File Transfer, OpenMTP): the user should quit it.
            if let owner, USBRegistry.isSystemImageCapture(owner),
               let seized = try? IOUSBHostInterface(__ioService: service, options: .deviceSeize,
                                                    queue: ioQueue, interestHandler: nil) {
                return seized
            }
            throw busy(owner.map(USBRegistry.friendlyOwnerName))
        }
    }

    private init(interface: IOUSBHostInterface, number: UInt8, alternate: UInt8) throws {
        self.interface = interface
        let configuration: UnsafePointer<IOUSBConfigurationDescriptor> = interface.configurationDescriptor
        let raw = UnsafeRawPointer(configuration)
        let totalLength = Int(raw.load(fromByteOffset: 2, as: UInt8.self))
            | Int(raw.load(fromByteOffset: 3, as: UInt8.self)) << 8
        let bytes = Array(UnsafeRawBufferPointer(start: raw, count: max(9, totalLength)))
        let all = USBDescriptorParser.endpoints(inConfiguration: bytes, interfaceNumber: number, alternateSetting: alternate)
        guard let endpoints = USBDescriptorParser.mtpEndpoints(all) else { throw MTPError.interfaceNotFound }
        self.endpoints = endpoints
        do {
            bulkIn = try interface.copyPipe(withAddress: Int(endpoints.bulkIn.address))
            bulkOut = try interface.copyPipe(withAddress: Int(endpoints.bulkOut.address))
        } catch {
            throw MTPError.transport("Couldn't open the phone's USB pipes: \(error.localizedDescription)")
        }
        interruptIn = endpoints.interruptIn.flatMap { try? interface.copyPipe(withAddress: Int($0.address)) }
    }

    deinit { close() }

    public func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        try write(bytes, timeout: timeout, endsTransfer: true)
    }

    /// Bytes written since the last piece that ended a transfer.
    private var transferBytes = 0

    public func write(_ bytes: [UInt8], timeout: TimeInterval, endsTransfer: Bool) throws {
        try checkOpen()
        var offset = 0
        repeat {
            let end = min(bytes.count, offset + Self.maxWriteChunk)
            try send(Data(bytes[offset..<end]), timeout: timeout)
            offset = end
        } while offset < bytes.count
        transferBytes += bytes.count
        guard endsTransfer else { return }
        // A transfer that ends exactly on a packet boundary needs a zero-length packet to end it.
        let total = transferBytes
        transferBytes = 0
        let packet = endpoints.bulkOut.maxPacketSize
        if packet > 0, total > 0, total % packet == 0 {
            try send(Data(), timeout: timeout)
        }
    }

    private func send(_ data: Data, timeout: TimeInterval) throws {
        let buffer = NSMutableData(data: data)
        var transferred = 0
        do {
            try bulkOut.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: timeout)
        } catch {
            throw map(error, pipe: bulkOut)
        }
    }

    public func read(maxLength: Int, timeout: TimeInterval) throws -> [UInt8] {
        try checkOpen()
        guard let buffer = NSMutableData(length: maxLength) else { throw MTPError.transport("Out of memory") }
        var transferred = 0
        do {
            try bulkIn.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: timeout)
        } catch {
            throw map(error, pipe: bulkIn)
        }
        let count = min(transferred, buffer.length)
        return [UInt8](UnsafeRawBufferPointer(start: buffer.bytes, count: count))
    }

    public func close() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        interface.destroy()
    }

    private func checkOpen() throws {
        closeLock.lock()
        defer { closeLock.unlock() }
        if isClosed { throw MTPError.notConnected }
    }

    private func map(_ error: Error, pipe: IOUSBHostPipe) -> MTPError {
        switch IOReturnCode.code(of: error) {
        case IOReturnCode.timeout:
            return .timeout
        case IOReturnCode.noDevice, IOReturnCode.notResponding, IOReturnCode.offline, IOReturnCode.aborted:
            return .deviceDisconnected
        default:
            try? pipe.clearStall()
            return .transport(error.localizedDescription)
        }
    }
}
#endif
