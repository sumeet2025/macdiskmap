import Foundation

// Codes from the PTP (ISO 15740 / PIMA 15740) and USB-IF MTP 1.1 specifications.
// Only what MacDiskMap needs to list storages and object metadata is here.

/// PTP/MTP generic container types.
public enum MTPContainerType: UInt16, Sendable {
    case command = 1
    case data = 2
    case response = 3
    case event = 4
}

/// Operation codes.
public enum MTPOperation {
    public static let getDeviceInfo: UInt16 = 0x1001
    public static let openSession: UInt16 = 0x1002
    public static let closeSession: UInt16 = 0x1003
    public static let getStorageIDs: UInt16 = 0x1004
    public static let getStorageInfo: UInt16 = 0x1005
    public static let getNumObjects: UInt16 = 0x1006
    public static let getObjectHandles: UInt16 = 0x1007
    public static let getObjectInfo: UInt16 = 0x1008
    public static let getObject: UInt16 = 0x1009
    public static let deleteObject: UInt16 = 0x100B
    public static let sendObjectInfo: UInt16 = 0x100C
    public static let sendObject: UInt16 = 0x100D
    // MTP extensions
    public static let getObjectPropsSupported: UInt16 = 0x9801
    public static let getObjectPropDesc: UInt16 = 0x9802
    public static let getObjectPropValue: UInt16 = 0x9803
    public static let getObjectPropList: UInt16 = 0x9805

    public static func name(_ code: UInt16) -> String {
        switch code {
        case getDeviceInfo: return "GetDeviceInfo"
        case openSession: return "OpenSession"
        case closeSession: return "CloseSession"
        case getStorageIDs: return "GetStorageIDs"
        case getStorageInfo: return "GetStorageInfo"
        case getNumObjects: return "GetNumObjects"
        case getObjectHandles: return "GetObjectHandles"
        case getObjectInfo: return "GetObjectInfo"
        case getObject: return "GetObject"
        case deleteObject: return "DeleteObject"
        case sendObjectInfo: return "SendObjectInfo"
        case sendObject: return "SendObject"
        case getObjectPropsSupported: return "GetObjectPropsSupported"
        case getObjectPropDesc: return "GetObjectPropDesc"
        case getObjectPropValue: return "GetObjectPropValue"
        case getObjectPropList: return "GetObjectPropList"
        default: return String(format: "Operation 0x%04X", code)
        }
    }
}

/// Response codes.
public enum MTPResponseCode {
    public static let ok: UInt16 = 0x2001
    public static let generalError: UInt16 = 0x2002
    public static let sessionNotOpen: UInt16 = 0x2003
    public static let invalidTransactionID: UInt16 = 0x2004
    public static let operationNotSupported: UInt16 = 0x2005
    public static let parameterNotSupported: UInt16 = 0x2006
    public static let incompleteTransfer: UInt16 = 0x2007
    public static let invalidStorageID: UInt16 = 0x2008
    public static let invalidObjectHandle: UInt16 = 0x2009
    public static let devicePropNotSupported: UInt16 = 0x200A
    public static let invalidObjectFormatCode: UInt16 = 0x200B
    public static let accessDenied: UInt16 = 0x200F
    public static let storeFull: UInt16 = 0x200C
    public static let storeNotAvailable: UInt16 = 0x2013
    public static let noValidObjectInfo: UInt16 = 0x2015
    public static let specificationByFormatUnsupported: UInt16 = 0x2014
    public static let invalidCodeFormat: UInt16 = 0x2016
    public static let deviceBusy: UInt16 = 0x2019
    public static let invalidParentObject: UInt16 = 0x201A
    public static let invalidParameter: UInt16 = 0x201D
    public static let sessionAlreadyOpen: UInt16 = 0x201E
    public static let transactionCancelled: UInt16 = 0x201F
    // MTP extensions
    public static let invalidObjectPropCode: UInt16 = 0xA801
    public static let invalidObjectPropFormat: UInt16 = 0xA802
    public static let invalidObjectPropValue: UInt16 = 0xA803
    public static let groupNotSupported: UInt16 = 0xA805
    public static let invalidDataset: UInt16 = 0xA806
    public static let specificationByGroupUnsupported: UInt16 = 0xA807
    public static let specificationByDepthUnsupported: UInt16 = 0xA808
    public static let objectPropNotSupported: UInt16 = 0xA80A

    public static func name(_ code: UInt16) -> String {
        switch code {
        case ok: return "OK"
        case generalError: return "General Error"
        case sessionNotOpen: return "Session Not Open"
        case invalidTransactionID: return "Invalid Transaction ID"
        case operationNotSupported: return "Operation Not Supported"
        case parameterNotSupported: return "Parameter Not Supported"
        case incompleteTransfer: return "Incomplete Transfer"
        case invalidStorageID: return "Invalid Storage ID"
        case invalidObjectHandle: return "Invalid Object Handle"
        case invalidObjectFormatCode: return "Invalid Object Format Code"
        case accessDenied: return "Access Denied"
        case storeFull: return "Store Full"
        case noValidObjectInfo: return "No Valid Object Info"
        case storeNotAvailable: return "Store Not Available"
        case specificationByFormatUnsupported: return "Specification By Format Unsupported"
        case invalidCodeFormat: return "Invalid Code Format"
        case deviceBusy: return "Device Busy"
        case invalidParentObject: return "Invalid Parent Object"
        case invalidParameter: return "Invalid Parameter"
        case sessionAlreadyOpen: return "Session Already Open"
        case transactionCancelled: return "Transaction Cancelled"
        case invalidObjectPropCode: return "Invalid Object Prop Code"
        case invalidObjectPropFormat: return "Invalid Object Prop Format"
        case invalidObjectPropValue: return "Invalid Object Prop Value"
        case groupNotSupported: return "Group Not Supported"
        case invalidDataset: return "Invalid Dataset"
        case specificationByGroupUnsupported: return "Specification By Group Unsupported"
        case specificationByDepthUnsupported: return "Specification By Depth Unsupported"
        case objectPropNotSupported: return "Object Prop Not Supported"
        default: return String(format: "0x%04X", code)
        }
    }
}

/// Object property codes (MTP).
public enum MTPObjectProperty {
    public static let storageID: UInt16 = 0xDC01
    public static let objectFormat: UInt16 = 0xDC02
    public static let protectionStatus: UInt16 = 0xDC03
    public static let objectSize: UInt16 = 0xDC04
    public static let associationType: UInt16 = 0xDC05
    public static let objectFileName: UInt16 = 0xDC07
    public static let dateCreated: UInt16 = 0xDC08
    public static let dateModified: UInt16 = 0xDC09
    public static let parentObject: UInt16 = 0xDC0B
    public static let name: UInt16 = 0xDC44
    public static let displayName: UInt16 = 0xDCE0
}

/// Object format codes MacDiskMap cares about.
public enum MTPObjectFormat {
    public static let undefined: UInt16 = 0x3000
    /// A folder.
    public static let association: UInt16 = 0x3001
}

/// PTP/MTP data type codes used in property lists.
public enum MTPDataType {
    public static let undefined: UInt16 = 0x0000
    public static let int8: UInt16 = 0x0001
    public static let uint8: UInt16 = 0x0002
    public static let int16: UInt16 = 0x0003
    public static let uint16: UInt16 = 0x0004
    public static let int32: UInt16 = 0x0005
    public static let uint32: UInt16 = 0x0006
    public static let int64: UInt16 = 0x0007
    public static let uint64: UInt16 = 0x0008
    public static let int128: UInt16 = 0x0009
    public static let uint128: UInt16 = 0x000A
    /// Arrays are the scalar code OR'd with this.
    public static let arrayFlag: UInt16 = 0x4000
    public static let string: UInt16 = 0xFFFF
}

/// Well-known special handle values.
public enum MTPHandle {
    /// GetObjectHandles parent parameter meaning "root of the storage".
    public static let root: UInt32 = 0xFFFF_FFFF
    /// "All" for storage IDs, object handles and property codes.
    public static let all: UInt32 = 0xFFFF_FFFF
}

/// The vendor extension ID that marks a PTP responder as an MTP device.
public let mtpVendorExtensionID: UInt32 = 0x0000_0006
