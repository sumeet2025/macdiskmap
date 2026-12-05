import Foundation

/// One endpoint from a USB configuration descriptor.
public struct USBEndpoint: Equatable, Sendable {
    public enum TransferType: UInt8, Sendable {
        case control = 0, isochronous = 1, bulk = 2, interrupt = 3
    }

    public var address: UInt8
    public var transferType: TransferType
    public var maxPacketSize: Int

    public var isIn: Bool { address & 0x80 != 0 }
}

/// The three endpoints an MTP interface has.
public struct MTPEndpoints: Equatable, Sendable {
    public var bulkIn: USBEndpoint
    public var bulkOut: USBEndpoint
    public var interruptIn: USBEndpoint?
}

/// Parses raw USB descriptors. Kept free of IOKit so it can be tested anywhere.
public enum USBDescriptorParser {
    static let interfaceType: UInt8 = 4
    static let endpointType: UInt8 = 5

    /// Endpoints of one interface/alternate setting inside a full configuration descriptor
    /// (the bytes `wTotalLength` covers).
    public static func endpoints(inConfiguration bytes: [UInt8], interfaceNumber: UInt8,
                                 alternateSetting: UInt8 = 0) -> [USBEndpoint] {
        var result: [USBEndpoint] = []
        var index = 0
        var inTarget = false
        while index + 2 <= bytes.count {
            let length = Int(bytes[index])
            let type = bytes[index + 1]
            guard length >= 2, index + length <= bytes.count else { break }
            if type == interfaceType, length >= 9 {
                inTarget = bytes[index + 2] == interfaceNumber && bytes[index + 3] == alternateSetting
            } else if type == endpointType, length >= 7, inTarget {
                let address = bytes[index + 2]
                let attributes = bytes[index + 3]
                let maxPacket = Int(bytes[index + 4]) | (Int(bytes[index + 5]) << 8)
                if let transfer = USBEndpoint.TransferType(rawValue: attributes & 0x03) {
                    result.append(USBEndpoint(address: address, transferType: transfer,
                                              maxPacketSize: maxPacket & 0x07FF))
                }
            }
            index += length
        }
        return result
    }

    /// Picks bulk IN, bulk OUT and (optional) interrupt IN.
    public static func mtpEndpoints(_ endpoints: [USBEndpoint]) -> MTPEndpoints? {
        guard let bulkIn = endpoints.first(where: { $0.transferType == .bulk && $0.isIn }),
              let bulkOut = endpoints.first(where: { $0.transferType == .bulk && !$0.isIn }) else { return nil }
        let interrupt = endpoints.first(where: { $0.transferType == .interrupt && $0.isIn })
        return MTPEndpoints(bulkIn: bulkIn, bulkOut: bulkOut, interruptIn: interrupt)
    }
}

/// How an interface identified itself as MTP/PTP.
public enum MTPInterfaceMatch: String, Sendable, Hashable {
    /// USB still-image class 6/1/1. Used by newer Android for MTP, by phones in PTP mode, and by cameras.
    case stillImage
    /// Vendor-specific class whose interface string says "MTP" (older Android kernels).
    case vendorMTP
}

public enum USBDeviceClassifier {
    public static let appleVendorID = 0x05AC

    /// Is this interface an MTP/PTP responder MacDiskMap can talk to?
    public static func mtpMatch(interfaceClass: Int, subclass: Int, protocol proto: Int, name: String?) -> MTPInterfaceMatch? {
        if interfaceClass == 6, subclass == 1, proto == 1 { return .stillImage }
        if interfaceClass == 0xFF, let name, name.range(of: "MTP", options: .caseInsensitive) != nil {
            return .vendorMTP
        }
        return nil
    }

    /// The ADB interface (vendor class, subclass 0x42, protocol 1), present when USB debugging is on.
    public static func isADB(interfaceClass: Int, subclass: Int, protocol proto: Int) -> Bool {
        interfaceClass == 0xFF && subclass == 0x42 && proto == 1
    }

    /// USB vendor IDs of Android phone makers, used only to spot a phone that's plugged in but
    /// not in File Transfer mode (so it has no MTP interface yet).
    public static let androidVendorIDs: Set<Int> = [
        0x18D1, // Google
        0x04E8, // Samsung
        0x22B8, // Motorola
        0x1004, // LG
        0x0BB4, // HTC
        0x0FCE, // Sony
        0x12D1, // Huawei
        0x2717, // Xiaomi
        0x2A70, // OnePlus
        0x22D9, // OPPO / realme
        0x2D95, // vivo
        0x19D2, // ZTE
        0x2E04, // HMD / Nokia
        0x2A45, // Meizu
        0x1EBF, // Coolpad
    ]

    /// A device worth listing as an Android phone even without an MTP interface.
    ///
    /// A phone set to "Charging only" shows no interfaces, or only vendor-specific ones such as ADB.
    /// Anything with a standard interface class (a Samsung SSD's mass storage, a keyboard's HID,
    /// audio, a hub) is some other gadget from the same maker, so it's left out.
    public static func looksLikeAndroidPhone(vendorID: Int, productName: String?, interfaceClasses: [Int], hasADB: Bool) -> Bool {
        if vendorID == appleVendorID { return false }
        if hasADB { return true }
        let onlyVendorSpecific = interfaceClasses.allSatisfy { $0 == 0xFF }
        guard onlyVendorSpecific else { return false }
        if androidVendorIDs.contains(vendorID) { return true }
        if let productName, productName.range(of: "android", options: .caseInsensitive) != nil { return true }
        return false
    }
}
