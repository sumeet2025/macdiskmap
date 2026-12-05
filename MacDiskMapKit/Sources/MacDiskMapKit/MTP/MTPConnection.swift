import Foundation

/// One open MTP session with a device, with every transaction run on a private serial queue.
///
/// MTP is strictly one transaction at a time, so a scan and a storage refresh can't overlap:
/// a call made while a scan runs waits for it.
public final class MTPConnection: @unchecked Sendable {
    public let queue: DispatchQueue
    private let session: MTPSession
    private let stateLock = NSLock()
    private var _closed = false
    private var closed: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _closed }
        set { stateLock.lock(); _closed = newValue; stateLock.unlock() }
    }

    /// Set by `open()`.
    public private(set) var deviceInfo: MTPDeviceInfo?

    public init(transport: MTPTransport, label: String = "MacDiskMap.MTP") {
        self.session = MTPSession(transport: transport)
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Runs `body` on the connection's queue. Cancelling the calling task sets the flag that
    /// `body` polls; a transfer already in flight finishes or times out first.
    public func perform<T>(_ body: @escaping (MTPSession, _ isCancelled: () -> Bool) throws -> T) async throws -> T {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                queue.async { [self] in
                    guard !closed else {
                        continuation.resume(throwing: MTPError.notConnected)
                        return
                    }
                    do {
                        let value = try body(session) { flag.isSet }
                        continuation.resume(returning: value)
                    } catch {
                        if let mtp = error as? MTPError, mtp.breaksSession {
                            // Bytes may be left in the pipes; nothing more can be trusted.
                            closeOnQueue()
                        }
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            flag.set()
        }
    }

    /// Reads device info, opens a session and lists storages. An empty list on an Android phone
    /// usually means it's locked: Android hides storage until the screen is unlocked.
    public func open() async throws -> (MTPDeviceInfo, [MTPStorageInfo]) {
        try await perform { session, _ in
            let info = try session.getDeviceInfo()
            self.deviceInfo = info
            try session.openSession()
            return (info, try Self.readStorages(session))
        }
    }

    public func storages() async throws -> [MTPStorageInfo] {
        try await perform { session, _ in try Self.readStorages(session) }
    }

    static func readStorages(_ session: MTPSession) throws -> [MTPStorageInfo] {
        let ids: [UInt32]
        do {
            ids = try session.getStorageIDs()
        } catch MTPError.response(_, let code) where code == MTPResponseCode.storeNotAvailable
                    || code == MTPResponseCode.deviceBusy || code == MTPResponseCode.accessDenied {
            return [] // locked
        }
        var result: [MTPStorageInfo] = []
        for id in ids {
            do {
                result.append(try session.getStorageInfo(id))
            } catch let error as MTPError where !error.breaksSession {
                continue
            }
        }
        return result
    }

    /// Scans one storage into a `FileNode` tree.
    public func scan(storage: MTPStorageInfo, deviceKey: String, options: MTPScanOptions = MTPScanOptions(),
                     progress: (@Sendable (ScanProgress) -> Void)? = nil) async throws -> MTPScanOutcome {
        let info = deviceInfo
        let rootURL = MTPLocation.url(deviceKey: deviceKey, storage: storage)
        return try await perform { session, isCancelled in
            // Refresh capacity so the summary matches what the scan saw.
            let current = (try? session.getStorageInfo(storage.storageID)) ?? storage
            return try MTPScanner(options: options).scan(session: session, deviceInfo: info, storage: current,
                                                         rootURL: rootURL, isCancelled: isCancelled, progress: progress)
        }
    }

    /// Re-lists one already-scanned folder on this connection and patches `folder` in place.
    public func refreshFolder(_ folder: FileNode, handle: UInt32, storage: MTPStorageInfo) async throws {
        let info = deviceInfo
        try await perform { session, isCancelled in
            try MTPScanner().refreshChildren(of: folder, handle: handle, session: session, storage: storage,
                                             canPropValue: info?.supports(MTPOperation.getObjectPropValue) ?? true,
                                             isCancelled: isCancelled)
        }
    }

    /// Closes the session and releases the USB interface. Safe to call more than once.
    public func close() {
        queue.async { [self] in closeOnQueue() }
    }

    /// True once closed, either explicitly or after an error that broke the session.
    public var isClosed: Bool { closed }

    private func closeOnQueue() {
        guard !closed else { return }
        closed = true
        session.closeSession()
        session.transport.close()
    }
}

final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock(); value = true; lock.unlock()
    }
}
