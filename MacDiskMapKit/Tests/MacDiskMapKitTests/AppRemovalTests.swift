import XCTest
@testable import MacDiskMapKit

final class AppRemovalTests: XCTestCase {
    // MARK: iPhone

    func testUninstallRequestAndProgress() throws {
        let request = InstallationProxy.uninstallRequest(bundleID: "com.example.Game")
        XCTAssertEqual(Plist.string(request["Command"]), "Uninstall")
        XCTAssertEqual(Plist.string(request["ApplicationIdentifier"]), "com.example.Game")
        XCTAssertNotNil(Plist.dict(request["ClientOptions"]))
        // Encodes as a plist.
        XCTAssertNoThrow(try PlistStreamConnection.frame(request))

        let progress = try InstallationProxy.parseProgress(["Status": "RemovingApplication", "PercentComplete": 40])
        XCTAssertEqual(progress.percent, 40)
        XCTAssertFalse(progress.done)
        XCTAssertTrue(try InstallationProxy.parseProgress(["Status": "Complete"]).done)
        XCTAssertThrowsError(try InstallationProxy.parseProgress(["Error": "APIInternalError", "ErrorDescription": "nope"])) {
            XCTAssertEqual($0 as? IOSDeviceError, .uninstallFailed("APIInternalError: nope"))
        }
    }

    func testUninstallOverFakeDevice() throws {
        let device = FakeIOSDevice()
        device.apps = [["CFBundleIdentifier": "com.throwaway", "ApplicationType": "User"]]
        var percents: [Int] = []
        try device.service().uninstall(udid: device.udid, bundleID: "com.throwaway") { percents.append($0) }
        XCTAssertEqual(percents, [50])
        XCTAssertTrue(device.log.contains("uninstall:com.throwaway"))
        XCTAssertTrue(device.log.contains("lockdown:StartService"))

        XCTAssertThrowsError(try device.service().uninstall(udid: device.udid, bundleID: "com.missing")) {
            guard case .uninstallFailed(let detail) = $0 as? IOSDeviceError else { return XCTFail("\($0)") }
            XCTAssertTrue(detail.contains("com.missing"))
        }
        // Built-in path when the tools aren't the backend.
        try IOSDeviceReader.uninstall(udid: device.udid, bundleID: "com.throwaway", viaTools: false,
                                      service: device.service(), tools: nil, retryDelay: 0)
        XCTAssertEqual(device.log.filter { $0 == "uninstall:com.throwaway" }.count, 2)
    }

    func testIdeviceinstallerOutput() {
        XCTAssertNoThrow(try IMobileDeviceTools.checkUninstallOutput("Uninstalling 'com.x'\nUninstall: Complete\n"))
        XCTAssertThrowsError(try IMobileDeviceTools.checkUninstallOutput("ERROR: Uninstall failed with error APIInternalError")) {
            guard case .uninstallFailed = $0 as? IOSDeviceError else { return XCTFail("\($0)") }
        }
    }

    // MARK: Android

    func testAndroidCommands() throws {
        XCTAssertEqual(try AndroidAppActions.command(.uninstall, package: "com.whatsapp"),
                       "pm uninstall com.whatsapp 2>&1; echo MDM_EXIT:$?")
        XCTAssertEqual(try AndroidAppActions.command(.clearData, package: "com.example_app.x1"),
                       "pm clear com.example_app.x1 2>&1; echo MDM_EXIT:$?")
        for bad in ["", "com.x; reboot", "com x", "$(id)", "com.x&&rm", ".hidden", "com.ü"] {
            XCTAssertThrowsError(try AndroidAppActions.command(.uninstall, package: bad), bad)
        }
    }

    func testAndroidOutputParsing() {
        XCTAssertNoThrow(try AndroidAppActions.parse("Success\nMDM_EXIT:0\n", action: .uninstall))
        XCTAssertNoThrow(try AndroidAppActions.parse("Success\n", action: .clearData))

        XCTAssertThrowsError(try AndroidAppActions.parse("Failure [DELETE_FAILED_INTERNAL_ERROR]\nMDM_EXIT:1", action: .uninstall)) {
            guard case .needsSecuritySetting(let detail) = $0 as? AndroidAppActionError else { return XCTFail("\($0)") }
            XCTAssertTrue(detail.contains("DELETE_FAILED_INTERNAL_ERROR"))
        }
        let security = """
        Exception occurred while executing 'clear':
        java.lang.SecurityException: PID 1234 does not have permission android.permission.CLEAR_APP_USER_DATA to clear data of package com.x
        \tat com.android.server.am.ActivityManagerService.clearApplicationUserData(ActivityManagerService.java:4321)
        MDM_EXIT:255
        """
        XCTAssertThrowsError(try AndroidAppActions.parse(security, action: .clearData)) {
            guard case .needsSecuritySetting(let detail) = $0 as? AndroidAppActionError else { return XCTFail("\($0)") }
            XCTAssertTrue(detail.contains("SecurityException"))
            XCTAssertTrue(($0 as? AndroidAppActionError)?.localizedDescription.contains("USB debugging (Security settings)") ?? false)
        }
        XCTAssertThrowsError(try AndroidAppActions.parse("Failed\nMDM_EXIT:1", action: .clearData)) {
            guard case .failed = $0 as? AndroidAppActionError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try AndroidAppActions.parse("Failure [not installed for 0]\nMDM_EXIT:1", action: .uninstall)) {
            guard case .failed(let detail) = $0 as? AndroidAppActionError else { return XCTFail("\($0)") }
            XCTAssertTrue(detail.contains("not installed"))
        }
        // "Success" with a failing exit status isn't success.
        XCTAssertThrowsError(try AndroidAppActions.parse("Success\nMDM_EXIT:1", action: .uninstall))
    }

    func testAndroidPerformThroughShell() throws {
        let shell = ScriptedShell(reply: "Success\nMDM_EXIT:0\n")
        try AndroidAppActions.perform(.uninstall, package: "com.throwaway", shell: shell)
        XCTAssertEqual(shell.commands, ["pm uninstall com.throwaway 2>&1; echo MDM_EXIT:$?"])

        let failing = ScriptedShell(error: ADBError.adbTool("Failure [DELETE_FAILED_USER_RESTRICTED]"))
        XCTAssertThrowsError(try AndroidAppActions.perform(.uninstall, package: "com.x", shell: failing)) {
            guard case .needsSecuritySetting = $0 as? AndroidAppActionError else { return XCTFail("\($0)") }
        }
        let gone = ScriptedShell(error: ADBError.disconnected)
        XCTAssertThrowsError(try AndroidAppActions.perform(.clearData, package: "com.x", shell: gone)) {
            XCTAssertEqual($0 as? ADBError, .disconnected)
        }
    }
}

private final class ScriptedShell: ADBShell {
    var commands: [String] = []
    let reply: String
    let error: Error?

    init(reply: String = "", error: Error? = nil) {
        self.reply = reply
        self.error = error
    }

    func shell(_ command: String, timeout: TimeInterval) throws -> String {
        commands.append(command)
        if let error { throw error }
        return reply
    }
}
