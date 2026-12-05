import Foundation
#if canImport(os)
import os
#endif

/// The steps of talking to an iPhone, so a failure can say exactly where it happened.
public enum IOSStep: String, Sendable {
    case usbmuxConnect = "usbmuxd connect"
    case listDevices = "usbmuxd ListDevices"
    case readPairRecord = "usbmuxd ReadPairRecord"
    case deviceConnect = "usbmuxd Connect"
    case queryType = "lockdown QueryType"
    case startSession = "lockdown StartSession"
    case tlsHandshake = "lockdown TLS handshake"
    case getValue = "lockdown GetValue"
    case startService = "lockdown StartService"
    case serviceConnect = "service connect"
    case serviceTLS = "service TLS handshake"
    case browse = "installation_proxy Browse"
    case uninstall = "installation_proxy Uninstall"
    case tools = "libimobiledevice tools"
}

/// Records the step an operation is on. One per attempt; never shared between operations.
public final class IOSStepTrace: @unchecked Sendable {
    public let operation: String
    private let lock = NSLock()
    private var currentStep: IOSStep?
    private var currentDetail: String?

    public init(_ operation: String) {
        self.operation = operation
    }

    public func enter(_ step: IOSStep, _ detail: String? = nil) {
        lock.lock()
        currentStep = step
        currentDetail = detail
        lock.unlock()
        IOSLog.debug("\(operation): \(step.rawValue)\(detail.map { " (\($0))" } ?? "")")
    }

    public var step: IOSStep? {
        lock.lock(); defer { lock.unlock() }
        return currentStep
    }

    /// "lockdown GetValue (com.apple.disk_usage)".
    public var stepDescription: String {
        lock.lock(); defer { lock.unlock() }
        guard let currentStep else { return "start" }
        return currentStep.rawValue + (currentDetail.map { " (\($0))" } ?? "")
    }
}

/// An iPhone error with the step it happened at. Use `iosDeviceError` to get at the cause.
public struct IOSStepError: Error, LocalizedError {
    public let operation: String
    public let step: String
    public let underlying: Error
    public let attempts: Int

    public init(operation: String, step: String, underlying: Error, attempts: Int) {
        self.operation = operation
        self.step = step
        self.underlying = underlying
        self.attempts = attempts
    }

    public var errorDescription: String? {
        let tries = attempts > 1 ? ", after \(attempts) tries" : ""
        return "\(underlying.localizedDescription) (Step: \(step)\(tries))"
    }
}

extension Error {
    /// The IOSDeviceError behind this error, looking through IOSStepError.
    public var iosDeviceError: IOSDeviceError? {
        if let error = self as? IOSDeviceError { return error }
        return (self as? IOSStepError)?.underlying as? IOSDeviceError
    }
}

extension IOSDeviceError {
    /// Failures that a fresh connection a moment later may not hit.
    public var isTransient: Bool {
        switch self {
        case .connectionClosed, .timeout, .protocolError, .connectionRefused: return true
        default: return false
        }
    }
}

/// os_log for the iPhone code (Console.app: subsystem com.appfarm33.macdiskmap, category iOS).
public enum IOSLog {
    #if canImport(os)
    private static let logger = Logger(subsystem: "com.appfarm33.macdiskmap", category: "iOS")
    #endif

    public static func debug(_ message: String) {
        #if canImport(os)
        logger.debug("\(message, privacy: .public)")
        #endif
    }

    public static func error(_ message: String) {
        #if canImport(os)
        logger.error("\(message, privacy: .public)")
        #endif
    }
}
