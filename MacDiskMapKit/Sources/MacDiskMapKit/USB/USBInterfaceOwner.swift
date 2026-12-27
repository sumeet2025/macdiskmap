import Foundation

/// Who holds a phone's USB interface, as IOKit records it in `UsbExclusiveOwner`, and what that
/// means when MacDiskMap can't open the interface.
public enum USBInterfaceOwner {
    /// kIOReturnExclusiveAccess, kIOReturnNotPermitted, kIOReturnInternalError.
    public static let exclusiveAccess: UInt32 = 0xE000_02C5
    public static let notPermitted: UInt32 = 0xE000_02E2
    public static let internalError: UInt32 = 0xE000_02C9

    public enum Holder: Equatable, Sendable {
        /// Another app, such as Android File Transfer or OpenMTP. The name is nil when unknown.
        case app(String?)
        /// A USB driver (DriverKit system extension) that claimed the interface, e.g. SamsungMTP.
        case driver(String)
    }

    /// "pid 512, Android File Transfer Agent" → "Android File Transfer Agent".
    public static func friendlyName(_ owner: String) -> String {
        if let comma = owner.firstIndex(of: ","), owner.lowercased().hasPrefix("pid") {
            return owner[owner.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        }
        return owner.trimmingCharacters(in: .whitespaces)
    }

    /// Apps are recorded as "pid <n>, <name>"; a driver is recorded by its own name ("SamsungMTP").
    public static func isDriver(_ owner: String) -> Bool {
        let trimmed = owner.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("pid") else { return true }
        let rest = lower.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return !(rest.first?.isNumber ?? false)
    }

    /// Samsung Smart Switch's DriverKit extensions (team EZ5B6482X4, "com.devguru.DriverKit.Samsung…").
    public static func isSamsungSmartSwitchDriver(_ owner: String) -> Bool {
        let name = friendlyName(owner).lowercased()
        return ["samsungmtp", "samsungcomposite", "samsungserial", "samsungacmcontrol",
                "samsungacmdata", "samsungaoa"].contains(name)
    }

    /// Name to show the user: "Samsung Smart Switch's USB driver", "the Foo USB driver", or the app name.
    public static func displayName(_ owner: String) -> String {
        let name = friendlyName(owner)
        if isSamsungSmartSwitchDriver(owner) { return "Samsung Smart Switch's USB driver" }
        if isDriver(owner) { return "the \(name) USB driver" }
        return name
    }

    /// Classifies a failed interface open. Returns nil when the failure isn't someone else holding
    /// the interface.
    ///
    /// Normally macOS reports kIOReturnExclusiveAccess or kIOReturnNotPermitted. A DriverKit driver
    /// that owns the interface (seen with SamsungMTP) makes the open fail with kIOReturnInternalError
    /// ("Failed to create IOUSBHostInterface.") instead, so that code counts too when an owner is recorded.
    public static func holder(openErrorCode code: UInt32, exclusiveOwner owner: String?) -> Holder? {
        let owner = owner?.trimmingCharacters(in: .whitespaces)
        let recorded = (owner?.isEmpty == false) ? owner : nil
        switch code {
        case exclusiveAccess, notPermitted:
            break
        case internalError where recorded != nil:
            break
        default:
            return nil
        }
        guard let recorded else { return .app(nil) }
        if isDriver(recorded) { return .driver(displayName(recorded)) }
        return .app(friendlyName(recorded))
    }
}

/// Steps shown when a phone can't be opened, in the phone's detail view.
public enum PhoneConnectionHelp {
    /// What to check on the phone itself.
    public static let phoneSteps: [String] = [
        "Unlock the phone. Android hides its files while the screen is locked.",
        "On the phone, swipe down and tap the USB notification, or open USB settings, and choose File Transfer. On Samsung phones this is “Transferring files / Android Auto”.",
        "If the phone asks whether to allow access, allow it.",
    ]

    /// System Settings > General > Login Items & Extensions, where Driver Extension and Smart Switch are listed.
    /// macOS has no public link that opens the Driver Extensions list or the Smart Switch extensions sheet itself.
    public static let driverExtensionsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    /// Label of the button that opens those settings.
    public static let openSettingsButtonTitle = "Open Login Items & Extensions…"

    /// What to do on the Mac when a USB driver holds the phone.
    public static func driverSteps(owner: String) -> [String] {
        let samsung = owner == "Samsung Smart Switch's USB driver"
        var steps: [String] = []
        if samsung {
            steps.append("Samsung Smart Switch installs USB drivers that take the phone's file-transfer connection as soon as it is plugged in. They keep holding it even when Smart Switch isn't open, so quitting Smart Switch doesn't release the phone.")
        } else {
            steps.append("\(owner.prefix(1).uppercased() + owner.dropFirst()) has claimed the phone's file-transfer connection. A driver keeps holding it even when the app that installed it isn't open.")
        }
        steps.append("MacDiskMap can't share that connection with the driver, and it doesn't force the driver off the phone, because that could interrupt the phone.")
        if samsung {
            steps.append("To let MacDiskMap read the phone, click “\(openSettingsButtonTitle)” below. In Login Items & Extensions, click the info button (i) next to Smart Switch, or next to Driver Extension, to see the Smart Switch extensions.")
            steps.append("Turn off SamsungMTP (com.devguru.DriverKit.SamsungMTP) and SamsungComposite (com.devguru.DriverKit.SamsungComposite). The other Samsung extensions, SamsungACMControl, SamsungACMData, SamsungAOA and SamsungSerial, are not the ones holding the file-transfer connection. You don't need to uninstall Smart Switch.")
            steps.append("Then unplug the phone and plug it back in, and click Try Again. Turn SamsungMTP and SamsungComposite back on when you want to use Smart Switch again.")
        } else {
            steps.append("To let MacDiskMap read the phone, click “\(openSettingsButtonTitle)” below. In Login Items & Extensions, click the info button (i) next to Driver Extension, or next to the app that installed the driver, and turn off the driver that is holding the phone. You don't need to uninstall the app.")
            steps.append("Then unplug the phone and plug it back in, and click Try Again. Turn the driver back on when you want to use that app again.")
        }
        return steps
    }

    /// Other apps that can hold the phone.
    public static let otherAppsStep =
        "If Android File Transfer, its menu-bar helper (Android File Transfer Agent), OpenMTP or another phone app is open, quit it, then click Try Again."
}
