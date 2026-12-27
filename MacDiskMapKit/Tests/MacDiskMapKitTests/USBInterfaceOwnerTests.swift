import XCTest
@testable import MacDiskMapKit

final class USBInterfaceOwnerTests: XCTestCase {
    private let exclusive: UInt32 = 0xE000_02C5
    private let notPermitted: UInt32 = 0xE000_02E2
    private let internalError: UInt32 = 0xE000_02C9

    func testSamsungMTPInternalErrorIsHeldBySmartSwitchDriver() {
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: internalError, exclusiveOwner: "SamsungMTP"),
                       .driver("Samsung Smart Switch's USB driver"))
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: internalError, exclusiveOwner: "SamsungComposite"),
                       .driver("Samsung Smart Switch's USB driver"))
    }

    func testDriverWithExclusiveAccessIsHeldByDriver() {
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: exclusive, exclusiveOwner: "SamsungMTP"),
                       .driver("Samsung Smart Switch's USB driver"))
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: notPermitted, exclusiveOwner: "SomeOtherDriver"),
                       .driver("the SomeOtherDriver USB driver"))
    }

    func testAppOwnerStaysBusy() {
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: exclusive, exclusiveOwner: "pid 512, Android File Transfer Agent"),
                       .app("Android File Transfer Agent"))
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: exclusive, exclusiveOwner: nil), .app(nil))
        XCTAssertEqual(USBInterfaceOwner.holder(openErrorCode: internalError, exclusiveOwner: "pid 77, OpenMTP"),
                       .app("OpenMTP"))
    }

    func testInternalErrorWithoutOwnerIsNotBusy() {
        XCTAssertNil(USBInterfaceOwner.holder(openErrorCode: internalError, exclusiveOwner: nil))
        XCTAssertNil(USBInterfaceOwner.holder(openErrorCode: internalError, exclusiveOwner: "  "))
    }

    func testOtherErrorsAreNotBusy() {
        XCTAssertNil(USBInterfaceOwner.holder(openErrorCode: 0xE000_02C0, exclusiveOwner: "SamsungMTP")) // noDevice
        XCTAssertNil(USBInterfaceOwner.holder(openErrorCode: 0xE000_02D6, exclusiveOwner: "SamsungMTP")) // timeout
    }

    func testDriverMessageNamesSmartSwitchAndPointsToThePhoneRow() {
        let message = MTPError.deviceHeldByDriver(owner: "Samsung Smart Switch's USB driver").localizedDescription
        XCTAssertTrue(message.contains("Samsung Smart Switch's USB driver"), message)
        XCTAssertTrue(message.contains("Click the phone in the sidebar"), message)
        XCTAssertFalse(message.hasPrefix("USB error"), message)
    }

    func testHelpCoversPhoneAndDriverSteps() {
        let phone = PhoneConnectionHelp.phoneSteps.joined(separator: " ")
        XCTAssertTrue(phone.contains("Unlock"))
        XCTAssertTrue(phone.contains("Transferring files / Android Auto"))
        let driver = PhoneConnectionHelp.driverSteps(owner: "Samsung Smart Switch's USB driver").joined(separator: " ")
        XCTAssertTrue(driver.contains("even when Smart Switch isn't open"))
        XCTAssertTrue(driver.contains("Turn off SamsungMTP"))
        XCTAssertTrue(driver.contains("SamsungComposite"))
        XCTAssertTrue(driver.contains("SamsungACMControl, SamsungACMData, SamsungAOA and SamsungSerial, are not the ones holding"))
        XCTAssertTrue(driver.contains("unplug the phone and plug it back in"))
        XCTAssertTrue(driver.contains("Turn SamsungMTP and SamsungComposite back on"))
        XCTAssertTrue(driver.contains("don't need to uninstall Smart Switch"))
        XCTAssertEqual(PhoneConnectionHelp.driverExtensionsSettingsURL.absoluteString,
                       "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
    }
}
