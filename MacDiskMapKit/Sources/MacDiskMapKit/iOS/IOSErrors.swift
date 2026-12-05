import Foundation

/// Everything that can go wrong talking to an iPhone or iPad over USB. The messages are written
/// for the person holding the device.
public enum IOSDeviceError: Error, Equatable, LocalizedError {
    /// macOS's device service (usbmuxd) couldn't be reached.
    case usbmuxUnavailable(String)
    /// The device isn't (or is no longer) connected.
    case notConnected
    /// usbmuxd has no pair record: the device hasn't trusted this Mac yet.
    case noPairRecord
    /// "Trust This Computer?" is showing on the device.
    case pairingPending
    /// Someone tapped Don't Trust.
    case pairingDenied
    /// The pair record no longer matches the device (trust was reset on the device).
    case invalidHostID
    /// The device is locked (or hasn't been unlocked since it restarted).
    case locked
    /// usbmuxd couldn't open a connection to the device's service port.
    case connectionRefused
    /// TLS isn't available in this build (Linux).
    case tlsUnavailable
    case tls(String)
    /// lockdownd answered with an error we don't map to anything more specific.
    case lockdown(String)
    case afc(code: UInt64, path: String)
    case protocolError(String)
    case connectionClosed
    case timeout
    /// A libimobiledevice command-line tool failed.
    case tool(String)
    /// installation_proxy refused to uninstall an app.
    case uninstallFailed(String)

    public var errorDescription: String? {
        switch self {
        case .usbmuxUnavailable(let detail):
            return "Couldn't reach macOS's device service (usbmuxd): \(detail)"
        case .notConnected:
            return "The iPhone isn't connected. Plug it in with a cable and unlock it."
        case .noPairRecord:
            return "This Mac isn't trusted by the iPhone yet. Unlock the iPhone and tap Trust when it asks. If it doesn't ask, open Finder, click the iPhone under Locations, and tap Trust on the iPhone."
        case .pairingPending:
            return "Tap Trust on the iPhone and enter its passcode."
        case .pairingDenied:
            return "The iPhone was told not to trust this Mac. To be asked again, on the iPhone open Settings › General › Transfer or Reset iPhone › Reset › Reset Location & Privacy, then plug it in again."
        case .invalidHostID:
            return "The iPhone no longer trusts this Mac. Unplug it, plug it back in, unlock it and tap Trust."
        case .locked:
            return "Unlock the iPhone. After a restart it doesn't share anything until it has been unlocked once."
        case .connectionRefused:
            return "The iPhone refused the connection. Unlock it and try again; if it keeps happening, unplug it and plug it back in."
        case .tlsUnavailable:
            return "Secure connections to iOS devices aren't available in this build."
        case .tls(let detail):
            return "Couldn't set up the secure connection to the iPhone: \(detail)"
        case .lockdown(let message):
            return "The iPhone answered with an error: \(message)"
        case .afc(let code, let path):
            return "Couldn't read \(path) on the iPhone (\(AFC.describe(code)))."
        case .protocolError(let detail):
            return "Unexpected answer from the iPhone: \(detail)"
        case .connectionClosed:
            return "The connection to the iPhone closed. It may have been unplugged."
        case .timeout:
            return "The iPhone stopped responding. Unplug it, plug it back in and try again."
        case .tool(let detail):
            return detail
        case .uninstallFailed(let detail):
            return "The iPhone couldn't uninstall it: \(detail)"
        }
    }

    /// Errors about trust and pairing, where the fix happens on the device.
    public var needsTrust: Bool {
        switch self {
        case .noPairRecord, .pairingPending, .invalidHostID: return true
        default: return false
        }
    }

    /// Native connection problems where the libimobiledevice tools may still work.
    public var allowsToolFallback: Bool {
        switch self {
        case .tls, .tlsUnavailable, .usbmuxUnavailable: return true
        default: return false
        }
    }
}

/// A cancellation flag that can be set from a task cancellation handler and polled from a scan.
public final class IOSCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}
