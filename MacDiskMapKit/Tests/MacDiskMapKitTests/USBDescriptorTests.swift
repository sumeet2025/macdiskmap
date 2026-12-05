import XCTest
@testable import MacDiskMapKit

final class USBDescriptorTests: XCTestCase {
    /// A Pixel-style configuration: MTP on interface 0 (class 6/1/1), ADB on interface 1.
    static let pixelConfiguration: [UInt8] = {
        var d: [UInt8] = [9, 2, 0, 0, 2, 1, 0, 0x80, 250] // configuration; total length patched below
        d += [9, 4, 0, 0, 3, 6, 1, 1, 5]                 // interface 0: still image, "MTP" string #5
        d += [7, 5, 0x81, 2, 0x00, 0x02, 0]              // bulk IN 0x81, 512
        d += [6, 0x30, 0, 0, 0, 0]                       // SuperSpeed companion-style extra descriptor (skipped)
        d += [7, 5, 0x01, 2, 0x00, 0x02, 0]              // bulk OUT 0x01, 512
        d += [7, 5, 0x82, 3, 0x1C, 0x00, 6]              // interrupt IN 0x82, 28
        d += [9, 4, 1, 0, 2, 0xFF, 0x42, 1, 6]           // interface 1: ADB
        d += [7, 5, 0x83, 2, 0x00, 0x02, 0]
        d += [7, 5, 0x02, 2, 0x00, 0x02, 0]
        d[2] = UInt8(d.count & 0xFF); d[3] = UInt8(d.count >> 8)
        return d
    }()

    func testFindsMTPEndpointsOfTheRightInterface() throws {
        let eps = USBDescriptorParser.endpoints(inConfiguration: Self.pixelConfiguration, interfaceNumber: 0)
        XCTAssertEqual(eps.count, 3)
        let mtp = try XCTUnwrap(USBDescriptorParser.mtpEndpoints(eps))
        XCTAssertEqual(mtp.bulkIn.address, 0x81)
        XCTAssertEqual(mtp.bulkOut.address, 0x01)
        XCTAssertEqual(mtp.bulkIn.maxPacketSize, 512)
        XCTAssertEqual(mtp.interruptIn?.address, 0x82)

        let adb = USBDescriptorParser.endpoints(inConfiguration: Self.pixelConfiguration, interfaceNumber: 1)
        XCTAssertEqual(adb.map(\.address), [0x83, 0x02])
        XCTAssertNil(USBDescriptorParser.endpoints(inConfiguration: Self.pixelConfiguration, interfaceNumber: 1)
            .filter { $0.transferType == .interrupt }.first)
    }

    func testStopsAtTruncatedDescriptors() {
        var bytes = Self.pixelConfiguration
        bytes.removeLast(10)
        bytes.append(contentsOf: [40, 5]) // claims 40 bytes, only 2 present
        let eps = USBDescriptorParser.endpoints(inConfiguration: bytes, interfaceNumber: 0)
        XCTAssertEqual(eps.count, 3)
        XCTAssertNil(USBDescriptorParser.mtpEndpoints([]))
    }

    func testClassifiesInterfaces() {
        XCTAssertEqual(USBDeviceClassifier.mtpMatch(interfaceClass: 6, subclass: 1, protocol: 1, name: nil), .stillImage)
        XCTAssertEqual(USBDeviceClassifier.mtpMatch(interfaceClass: 0xFF, subclass: 0xFF, protocol: 0, name: "MTP"), .vendorMTP)
        XCTAssertEqual(USBDeviceClassifier.mtpMatch(interfaceClass: 0xFF, subclass: 0xFF, protocol: 0, name: "mtp"), .vendorMTP)
        XCTAssertNil(USBDeviceClassifier.mtpMatch(interfaceClass: 0xFF, subclass: 0x42, protocol: 1, name: "ADB Interface"))
        XCTAssertNil(USBDeviceClassifier.mtpMatch(interfaceClass: 0xFF, subclass: 0xFF, protocol: 0, name: nil))
        XCTAssertNil(USBDeviceClassifier.mtpMatch(interfaceClass: 8, subclass: 6, protocol: 0x50, name: nil))
        XCTAssertTrue(USBDeviceClassifier.isADB(interfaceClass: 0xFF, subclass: 0x42, protocol: 1))
    }

    func testSpotsPhonesNotInFileTransfer() {
        // Pixel on "Charging only": Google vendor ID, no interfaces.
        XCTAssertTrue(USBDeviceClassifier.looksLikeAndroidPhone(vendorID: 0x18D1, productName: "Pixel 8", interfaceClasses: [], hasADB: false))
        // Any vendor with ADB on.
        XCTAssertTrue(USBDeviceClassifier.looksLikeAndroidPhone(vendorID: 0x1234, productName: nil, interfaceClasses: [0xFF], hasADB: true))
        // A Samsung T7 SSD is mass storage, not a phone.
        XCTAssertFalse(USBDeviceClassifier.looksLikeAndroidPhone(vendorID: 0x04E8, productName: "Portable SSD T7", interfaceClasses: [8], hasADB: false))
        // Apple devices never.
        XCTAssertFalse(USBDeviceClassifier.looksLikeAndroidPhone(vendorID: 0x05AC, productName: "iPhone", interfaceClasses: [], hasADB: false))
        XCTAssertFalse(USBDeviceClassifier.looksLikeAndroidPhone(vendorID: 0x046D, productName: "USB Receiver", interfaceClasses: [3], hasADB: false))
    }
}
