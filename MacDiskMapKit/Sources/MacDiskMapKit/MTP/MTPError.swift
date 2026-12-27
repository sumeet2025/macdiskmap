import Foundation

/// Errors from talking to an MTP device.
public enum MTPError: Error, LocalizedError, Equatable, Sendable {
    /// A packet or dataset didn't parse.
    case malformed(String)
    /// The device broke the container/transaction sequence (wrong type, wrong transaction ID).
    case protocolViolation(String)
    /// The device answered an operation with a non-OK response code.
    case response(operation: UInt16, code: UInt16)
    /// A USB transfer didn't finish in time.
    case timeout
    /// A USB-level failure.
    case transport(String)
    /// Another app holds the phone's MTP interface.
    case deviceBusy(owner: String?)
    /// A USB driver (DriverKit system extension), such as Samsung Smart Switch's, holds the phone's MTP interface.
    case deviceHeldByDriver(owner: String)
    /// The phone was unplugged or re-enumerated.
    case deviceDisconnected
    /// No MTP interface could be found or opened.
    case interfaceNotFound
    /// The connection was closed.
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .malformed(let what):
            return "The phone sent data MacDiskMap couldn't read (\(what))."
        case .protocolViolation(let what):
            return "The phone's file-transfer connection got out of step (\(what)). Unplug the phone and plug it back in."
        case .response(let operation, let code):
            return "The phone answered “\(MTPResponseCode.name(code))” to \(MTPOperation.name(operation))."
        case .timeout:
            return "The phone stopped responding. Make sure it's unlocked, then unplug it and plug it back in."
        case .transport(let message):
            return "USB error: \(message)"
        case .deviceBusy(let owner):
            let who = owner.map { " (\($0))" } ?? ""
            return "Another app is using the phone's USB connection\(who). Quit Android File Transfer and its menu-bar helper, Android File Transfer Agent, and any other phone apps such as OpenMTP, then click Connect."
        case .deviceHeldByDriver(let owner):
            return "\(owner.prefix(1).uppercased() + owner.dropFirst()) is holding the phone's USB connection, so MacDiskMap can't open it. Click the phone in the sidebar to see what to do."
        case .deviceDisconnected:
            return "The phone was disconnected."
        case .interfaceNotFound:
            return "The phone isn't offering File Transfer (MTP). On the phone, tap the USB notification and choose File Transfer."
        case .notConnected:
            return "The phone isn't connected."
        }
    }

    /// The response code, if this is a response error.
    public var responseCode: UInt16? {
        if case .response(_, let code) = self { return code }
        return nil
    }

    /// True for failures after which the session can't be trusted (bytes may be left in the pipe).
    public var breaksSession: Bool {
        switch self {
        case .response, .malformed: return false
        default: return true
        }
    }
}
