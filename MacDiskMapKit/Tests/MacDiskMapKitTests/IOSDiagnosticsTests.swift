import XCTest
@testable import MacDiskMapKit

final class IOSDiagnosticsTests: XCTestCase {
    func testDroppedConnectionIsRetriedOnceOnFreshSockets() throws {
        let device = FakeIOSDevice()
        device.diskUsageDrops = 1
        let (overview, source) = try IOSDeviceReader.overview(udid: device.udid, service: device.service(), tools: nil, retryDelay: 0)
        XCTAssertEqual(source, "USB")
        XCTAssertEqual(overview.name, "Sumeet's iPhone")
        // Two full rounds: list, pair record, connect, QueryType, StartSession each time.
        XCTAssertEqual(device.log.filter { $0 == "lockdown:StartSession" }.count, 2)
        XCTAssertEqual(device.log.filter { $0 == "mux:ListDevices" }.count, 2)
    }

    func testFailureNamesTheStep() {
        let device = FakeIOSDevice()
        device.diskUsageDrops = 2
        XCTAssertThrowsError(try IOSDeviceReader.overview(udid: device.udid, service: device.service(), tools: nil, retryDelay: 0)) { error in
            guard let stepError = error as? IOSStepError else { return XCTFail("\(error)") }
            XCTAssertEqual(stepError.step, "lockdown GetValue (com.apple.disk_usage)")
            XCTAssertEqual(stepError.attempts, 2)
            XCTAssertEqual(error.iosDeviceError, .connectionClosed)
            XCTAssertTrue(error.localizedDescription.contains("Step: lockdown GetValue (com.apple.disk_usage)"))
            XCTAssertTrue(error.localizedDescription.contains("after 2 tries"))
        }
    }

    func testTrustProblemsAreNotRetried() {
        let device = FakeIOSDevice()
        device.startSessionError = "PasswordProtected"
        XCTAssertThrowsError(try IOSDeviceReader.overview(udid: device.udid, service: device.service(), tools: nil, retryDelay: 0)) { error in
            XCTAssertEqual(error.iosDeviceError, .locked)
            XCTAssertEqual((error as? IOSStepError)?.step, "lockdown StartSession")
            XCTAssertEqual((error as? IOSStepError)?.attempts, 1)
        }
        XCTAssertEqual(device.log.filter { $0 == "lockdown:StartSession" }.count, 1)
    }

    func testMissingDeviceNamesListDevices() {
        let device = FakeIOSDevice()
        XCTAssertThrowsError(try IOSDeviceReader.apps(udid: "someone-else", service: device.service(), tools: nil, retryDelay: 0)) { error in
            XCTAssertEqual(error.iosDeviceError, .notConnected)
            XCTAssertEqual((error as? IOSStepError)?.step, "usbmuxd ListDevices")
        }
    }

    func testUninstallIsNotResentAfterItReachedTheDevice() {
        let device = FakeIOSDevice()
        XCTAssertThrowsError(try IOSDeviceReader.uninstall(udid: device.udid, bundleID: "com.missing", viaTools: false,
                                                           service: device.service(), tools: nil, retryDelay: 0)) { error in
            XCTAssertEqual((error as? IOSStepError)?.step, "installation_proxy Uninstall (com.missing)")
        }
        XCTAssertEqual(device.log.filter { $0 == "uninstall:com.missing" }.count, 1)
    }
}
