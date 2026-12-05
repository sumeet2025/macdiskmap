import Foundation

/// GetDeviceInfo dataset.
public struct MTPDeviceInfo: Equatable, Sendable {
    public var standardVersion: UInt16
    public var vendorExtensionID: UInt32
    public var vendorExtensionVersion: UInt16
    public var vendorExtensionDescription: String
    public var functionalMode: UInt16
    public var operationsSupported: [UInt16]
    public var eventsSupported: [UInt16]
    public var devicePropertiesSupported: [UInt16]
    public var captureFormats: [UInt16]
    public var playbackFormats: [UInt16]
    public var manufacturer: String
    public var model: String
    public var deviceVersion: String
    public var serialNumber: String

    public init(standardVersion: UInt16 = 100, vendorExtensionID: UInt32 = mtpVendorExtensionID,
                vendorExtensionVersion: UInt16 = 100, vendorExtensionDescription: String = "microsoft.com: 1.0;",
                functionalMode: UInt16 = 0, operationsSupported: [UInt16] = [], eventsSupported: [UInt16] = [],
                devicePropertiesSupported: [UInt16] = [], captureFormats: [UInt16] = [], playbackFormats: [UInt16] = [],
                manufacturer: String = "", model: String = "", deviceVersion: String = "", serialNumber: String = "") {
        self.standardVersion = standardVersion
        self.vendorExtensionID = vendorExtensionID
        self.vendorExtensionVersion = vendorExtensionVersion
        self.vendorExtensionDescription = vendorExtensionDescription
        self.functionalMode = functionalMode
        self.operationsSupported = operationsSupported
        self.eventsSupported = eventsSupported
        self.devicePropertiesSupported = devicePropertiesSupported
        self.captureFormats = captureFormats
        self.playbackFormats = playbackFormats
        self.manufacturer = manufacturer
        self.model = model
        self.deviceVersion = deviceVersion
        self.serialNumber = serialNumber
    }

    public static func decode(_ bytes: [UInt8]) throws -> MTPDeviceInfo {
        var r = MTPReader(bytes)
        return MTPDeviceInfo(
            standardVersion: try r.u16(),
            vendorExtensionID: try r.u32(),
            vendorExtensionVersion: try r.u16(),
            vendorExtensionDescription: try r.string(),
            functionalMode: try r.u16(),
            operationsSupported: try r.u16Array(),
            eventsSupported: try r.u16Array(),
            devicePropertiesSupported: try r.u16Array(),
            captureFormats: try r.u16Array(),
            playbackFormats: try r.u16Array(),
            manufacturer: try r.string(),
            model: try r.string(),
            deviceVersion: try r.string(),
            // A few devices end the dataset early; the serial is optional for MacDiskMap.
            serialNumber: (try? r.string()) ?? ""
        )
    }

    public func encoded() -> [UInt8] {
        var w = MTPWriter()
        w.u16(standardVersion); w.u32(vendorExtensionID); w.u16(vendorExtensionVersion)
        w.string(vendorExtensionDescription); w.u16(functionalMode)
        w.u16Array(operationsSupported); w.u16Array(eventsSupported); w.u16Array(devicePropertiesSupported)
        w.u16Array(captureFormats); w.u16Array(playbackFormats)
        w.string(manufacturer); w.string(model); w.string(deviceVersion); w.string(serialNumber)
        return w.bytes
    }

    public func supports(_ operation: UInt16) -> Bool { operationsSupported.contains(operation) }

    /// MTP proper, as opposed to a plain PTP camera (or a phone in PTP / "Transfer photos" mode,
    /// which only shows camera folders).
    public var isMTP: Bool {
        vendorExtensionID == mtpVendorExtensionID
            || vendorExtensionDescription.lowercased().contains("microsoft.com")
    }

    /// "Pixel 8", or "Samsung SM-S918B" when the model doesn't already name the maker.
    public var displayName: String {
        let model = self.model.trimmingCharacters(in: .whitespaces)
        let maker = manufacturer.trimmingCharacters(in: .whitespaces)
        if model.isEmpty { return maker.isEmpty ? "Android Phone" : maker }
        if maker.isEmpty || model.lowercased().contains(maker.lowercased()) || maker.lowercased() == "google" {
            return model
        }
        return "\(maker.capitalized) \(model)"
    }
}

/// GetStorageInfo dataset plus the storage ID it describes.
public struct MTPStorageInfo: Equatable, Hashable, Sendable {
    public var storageID: UInt32
    public var storageType: UInt16
    public var filesystemType: UInt16
    public var accessCapability: UInt16
    public var maxCapacity: UInt64
    public var freeSpaceInBytes: UInt64
    public var freeSpaceInObjects: UInt32
    public var storageDescription: String
    public var volumeIdentifier: String

    public init(storageID: UInt32, storageType: UInt16 = 3, filesystemType: UInt16 = 2, accessCapability: UInt16 = 0,
                maxCapacity: UInt64, freeSpaceInBytes: UInt64, freeSpaceInObjects: UInt32 = 0xFFFF_FFFF,
                storageDescription: String, volumeIdentifier: String = "") {
        self.storageID = storageID
        self.storageType = storageType
        self.filesystemType = filesystemType
        self.accessCapability = accessCapability
        self.maxCapacity = maxCapacity
        self.freeSpaceInBytes = freeSpaceInBytes
        self.freeSpaceInObjects = freeSpaceInObjects
        self.storageDescription = storageDescription
        self.volumeIdentifier = volumeIdentifier
    }

    public static func decode(_ bytes: [UInt8], storageID: UInt32) throws -> MTPStorageInfo {
        var r = MTPReader(bytes)
        return MTPStorageInfo(
            storageID: storageID,
            storageType: try r.u16(),
            filesystemType: try r.u16(),
            accessCapability: try r.u16(),
            maxCapacity: try r.u64(),
            freeSpaceInBytes: try r.u64(),
            freeSpaceInObjects: try r.u32(),
            storageDescription: try r.string(),
            volumeIdentifier: (try? r.string()) ?? ""
        )
    }

    public func encoded() -> [UInt8] {
        var w = MTPWriter()
        w.u16(storageType); w.u16(filesystemType); w.u16(accessCapability)
        w.u64(maxCapacity); w.u64(freeSpaceInBytes); w.u32(freeSpaceInObjects)
        w.string(storageDescription); w.string(volumeIdentifier)
        return w.bytes
    }

    public var usedBytes: UInt64 { maxCapacity > freeSpaceInBytes ? maxCapacity - freeSpaceInBytes : 0 }

    public var usedFraction: Double? {
        maxCapacity > 0 ? Double(usedBytes) / Double(maxCapacity) : nil
    }

    /// "Internal shared storage", "SD card", or a fallback.
    public var displayName: String {
        let d = storageDescription.trimmingCharacters(in: .whitespaces)
        if !d.isEmpty { return d }
        let v = volumeIdentifier.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty { return v }
        return String(format: "Storage %08X", storageID)
    }

    /// Removable storage such as an SD card: storage type 2 (removable ROM) or 4 (removable RAM).
    public var isRemovable: Bool { storageType == 2 || storageType == 4 }
}

/// GetObjectInfo dataset (the fields MacDiskMap uses, plus what's needed to re-encode for tests).
public struct MTPObjectInfo: Equatable, Sendable {
    public var storageID: UInt32
    public var objectFormat: UInt16
    public var protectionStatus: UInt16
    /// 0xFFFFFFFF means the object is 4 GiB or larger; ask for ObjectSize (a UINT64 property) instead.
    public var compressedSize: UInt32
    public var parentObject: UInt32
    public var associationType: UInt16
    public var filename: String
    public var captureDate: String
    public var modificationDate: String

    public init(storageID: UInt32, objectFormat: UInt16, protectionStatus: UInt16 = 0, compressedSize: UInt32,
                parentObject: UInt32, associationType: UInt16 = 0, filename: String,
                captureDate: String = "", modificationDate: String = "") {
        self.storageID = storageID
        self.objectFormat = objectFormat
        self.protectionStatus = protectionStatus
        self.compressedSize = compressedSize
        self.parentObject = parentObject
        self.associationType = associationType
        self.filename = filename
        self.captureDate = captureDate
        self.modificationDate = modificationDate
    }

    public static func decode(_ bytes: [UInt8]) throws -> MTPObjectInfo {
        var r = MTPReader(bytes)
        let storageID = try r.u32()
        let format = try r.u16()
        let protection = try r.u16()
        let size = try r.u32()
        _ = try r.u16() // thumb format
        _ = try r.u32() // thumb compressed size
        _ = try r.u32() // thumb width
        _ = try r.u32() // thumb height
        _ = try r.u32() // image width
        _ = try r.u32() // image height
        _ = try r.u32() // image bit depth
        let parent = try r.u32()
        let association = try r.u16()
        _ = try r.u32() // association desc
        _ = try r.u32() // sequence number
        let filename = try r.string()
        let capture = (try? r.string()) ?? ""
        let modified = (try? r.string()) ?? ""
        return MTPObjectInfo(storageID: storageID, objectFormat: format, protectionStatus: protection,
                             compressedSize: size, parentObject: parent, associationType: association,
                             filename: filename, captureDate: capture, modificationDate: modified)
    }

    public func encoded() -> [UInt8] {
        var w = MTPWriter()
        w.u32(storageID); w.u16(objectFormat); w.u16(protectionStatus); w.u32(compressedSize)
        w.u16(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0)
        w.u32(parentObject); w.u16(associationType); w.u32(0); w.u32(0)
        w.string(filename); w.string(captureDate); w.string(modificationDate); w.string("")
        return w.bytes
    }

    public var isFolder: Bool { objectFormat == MTPObjectFormat.association }
    /// nil when the size needs the 64-bit ObjectSize property.
    public var size: UInt64? { compressedSize == 0xFFFF_FFFF ? nil : UInt64(compressedSize) }
}

/// A typed property value.
public enum MTPValue: Equatable, Sendable {
    case signed(Int64)
    case unsigned(UInt64)
    /// INT128 / UINT128, kept as raw little-endian bytes.
    case wide([UInt8])
    case string(String)
    case array([MTPValue])

    public var uint64: UInt64? {
        switch self {
        case .unsigned(let v): return v
        case .signed(let v): return v >= 0 ? UInt64(v) : nil
        case .wide(let bytes):
            // Fits if the high 8 bytes are zero.
            guard bytes.count == 16, bytes[8...].allSatisfy({ $0 == 0 }) else { return nil }
            var v: UInt64 = 0
            for i in 0..<8 { v |= UInt64(bytes[i]) << (8 * UInt64(i)) }
            return v
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    static func read(type: UInt16, from r: inout MTPReader) throws -> MTPValue {
        switch type {
        case MTPDataType.int8: return .signed(Int64(Int8(bitPattern: try r.u8())))
        case MTPDataType.uint8: return .unsigned(UInt64(try r.u8()))
        case MTPDataType.int16: return .signed(Int64(Int16(bitPattern: try r.u16())))
        case MTPDataType.uint16: return .unsigned(UInt64(try r.u16()))
        case MTPDataType.int32: return .signed(Int64(Int32(bitPattern: try r.u32())))
        case MTPDataType.uint32: return .unsigned(UInt64(try r.u32()))
        case MTPDataType.int64: return .signed(Int64(bitPattern: try r.u64()))
        case MTPDataType.uint64: return .unsigned(try r.u64())
        case MTPDataType.int128, MTPDataType.uint128: return .wide(try r.raw(16))
        case MTPDataType.string: return .string(try r.string())
        default:
            if type & MTPDataType.arrayFlag != 0 {
                let element = type & ~MTPDataType.arrayFlag
                guard let size = scalarSize(element) else {
                    throw MTPError.malformed(String(format: "array of unknown data type 0x%04X", element))
                }
                return .array(try r.array(elementSize: size) { try MTPValue.read(type: element, from: &$0) })
            }
            throw MTPError.malformed(String(format: "unknown data type 0x%04X", type))
        }
    }

    static func scalarSize(_ type: UInt16) -> Int? {
        switch type {
        case MTPDataType.int8, MTPDataType.uint8: return 1
        case MTPDataType.int16, MTPDataType.uint16: return 2
        case MTPDataType.int32, MTPDataType.uint32: return 4
        case MTPDataType.int64, MTPDataType.uint64: return 8
        case MTPDataType.int128, MTPDataType.uint128: return 16
        default: return nil
        }
    }

    /// Encodes the value as `type` (for tests and fake devices).
    public func write(type: UInt16, to w: inout MTPWriter) {
        switch (type, self) {
        case (MTPDataType.int8, .signed(let v)): w.u8(UInt8(bitPattern: Int8(truncatingIfNeeded: v)))
        case (MTPDataType.uint8, .unsigned(let v)): w.u8(UInt8(truncatingIfNeeded: v))
        case (MTPDataType.int16, .signed(let v)): w.u16(UInt16(bitPattern: Int16(truncatingIfNeeded: v)))
        case (MTPDataType.uint16, .unsigned(let v)): w.u16(UInt16(truncatingIfNeeded: v))
        case (MTPDataType.int32, .signed(let v)): w.u32(UInt32(bitPattern: Int32(truncatingIfNeeded: v)))
        case (MTPDataType.uint32, .unsigned(let v)): w.u32(UInt32(truncatingIfNeeded: v))
        case (MTPDataType.int64, .signed(let v)): w.u64(UInt64(bitPattern: v))
        case (MTPDataType.uint64, .unsigned(let v)): w.u64(v)
        case (MTPDataType.int128, .wide(let b)), (MTPDataType.uint128, .wide(let b)):
            w.raw(Array((b + [UInt8](repeating: 0, count: 16)).prefix(16)))
        case (MTPDataType.string, .string(let s)): w.string(s)
        case (_, .array(let values)) where type & MTPDataType.arrayFlag != 0:
            w.u32(UInt32(values.count))
            for v in values { v.write(type: type & ~MTPDataType.arrayFlag, to: &w) }
        default:
            // Mismatched type/value: write a zero of the right width so the stream stays parseable.
            if let size = MTPValue.scalarSize(type) { w.raw([UInt8](repeating: 0, count: size)) }
            else if type == MTPDataType.string { w.u8(0) }
            else { w.u32(0) }
        }
    }
}

/// One element of a GetObjectPropList dataset.
public struct MTPPropListEntry: Equatable, Sendable {
    public var handle: UInt32
    public var property: UInt16
    public var dataType: UInt16
    public var value: MTPValue

    public init(handle: UInt32, property: UInt16, dataType: UInt16, value: MTPValue) {
        self.handle = handle
        self.property = property
        self.dataType = dataType
        self.value = value
    }
}

public enum MTPPropList {
    /// Decodes a GetObjectPropList dataset: UINT32 element count, then (handle, property, type, value).
    public static func decode(_ bytes: [UInt8]) throws -> [MTPPropListEntry] {
        var r = MTPReader(bytes)
        // Smallest element: 4 + 2 + 2 + 1 (UINT8 or empty string).
        return try r.array(elementSize: 9) { r in
            let handle = try r.u32()
            let property = try r.u16()
            let type = try r.u16()
            let value = try MTPValue.read(type: type, from: &r)
            return MTPPropListEntry(handle: handle, property: property, dataType: type, value: value)
        }
    }

    public static func encode(_ entries: [MTPPropListEntry]) -> [UInt8] {
        var w = MTPWriter()
        w.u32(UInt32(entries.count))
        for e in entries {
            w.u32(e.handle); w.u16(e.property); w.u16(e.dataType)
            e.value.write(type: e.dataType, to: &w)
        }
        return w.bytes
    }
}
