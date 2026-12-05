import Foundation
import MacDiskMapKit

/// Where the Apps view for a phone is.
enum PhoneAppsPhase: Equatable {
    case idle
    /// No ADB interface: USB debugging is off.
    case debuggingOff
    case connecting
    /// The phone is showing "Allow USB debugging?".
    case waitingForApproval
    case loading
    case loaded
    case unauthorized
    /// Another program (an adb server, Android Studio) holds the debugging interface and no adb was found.
    case busy(owner: String?)
    case failed(String)

    var isWorking: Bool {
        switch self {
        case .connecting, .waitingForApproval, .loading: return true
        default: return false
        }
    }
}

struct PhoneAppsState {
    var phase: PhoneAppsPhase = .idle
    /// The last report, kept while reloading and after unplugging.
    var report: AndroidAppsReport?
    var loadedAt: Date?
    /// "USB debugging" or "adb (/opt/homebrew/bin/adb)".
    var source: String?
    var attempt = 0
    /// A forced reload asked for while a read was running (e.g. right after an uninstall).
    var queuedReload: PhoneStorageContext?
}

/// Reading runs only `dumpsys diskstats`, `pm list packages` and `getprop`. Uninstall and Clear
/// Data are in AppRemoval.swift.
extension AndroidDeviceStore {
    func appsState(_ key: String) -> PhoneAppsState {
        apps[key] ?? PhoneAppsState()
    }

    /// Reads app sizes over USB debugging. Keeps a loaded report unless `force`.
    func loadApps(_ key: String, context: PhoneStorageContext, force: Bool = false) {
        var state = appsState(key)
        if state.phase.isWorking {
            // That read may have started before an uninstall; read again when it ends.
            if force {
                state.queuedReload = context
                apps[key] = state
            }
            return
        }
        state.queuedReload = nil
        if state.phase == .loaded && !force { return }
        guard let candidate = usbCandidate(key) else {
            if state.report == nil {
                state.phase = .failed("Connect the phone with a USB cable to see its apps.")
            }
            apps[key] = state
            return
        }
        guard let adbInterface = candidate.adbInterfaceRegistryID else {
            state.phase = .debuggingOff
            apps[key] = state
            return
        }
        state.attempt += 1
        let attempt = state.attempt
        state.phase = .connecting
        apps[key] = state

        let serial = candidate.serialNumber
        let onApproval: @Sendable () -> Void = { [weak self] in
            let store = self
            Task { @MainActor in store?.setAppsPhase(key, attempt: attempt, .waitingForApproval) }
        }
        let onLoading: @Sendable () -> Void = { [weak self] in
            let store = self
            Task { @MainActor in store?.setAppsPhase(key, attempt: attempt, .loading) }
        }
        Task { @MainActor [weak self] in
            let outcome = await Self.fetchApps(adbInterfaceID: adbInterface, serial: serial, context: context,
                                               onApproval: onApproval, onLoading: onLoading)
            self?.finishApps(key, attempt: attempt, outcome: outcome)
        }
    }

    private func setAppsPhase(_ key: String, attempt: Int, _ phase: PhoneAppsPhase) {
        guard var state = apps[key], state.attempt == attempt, state.phase.isWorking else { return }
        state.phase = phase
        apps[key] = state
    }

    private func finishApps(_ key: String, attempt: Int, outcome: Result<FetchedApps, Error>) {
        guard var state = apps[key], state.attempt == attempt else { return }
        switch outcome {
        case .success(let fetched):
            state.phase = .loaded
            state.report = fetched.report
            state.loadedAt = Date()
            state.source = fetched.source
        case .failure(let error):
            switch error {
            case ADBError.busy(let owner): state.phase = .busy(owner: owner)
            case ADBError.unauthorized: state.phase = .unauthorized
            case ADBError.debuggingDisabled, MTPError.interfaceNotFound: state.phase = .debuggingOff
            case is CancellationError: state.phase = .idle
            default: state.phase = .failed(error.localizedDescription)
            }
        }
        let queued = state.queuedReload
        state.queuedReload = nil
        apps[key] = state
        if let queued { loadApps(key, context: queued, force: true) }
    }

    fileprivate struct FetchedApps: Sendable {
        let report: AndroidAppsReport
        let source: String
    }

    /// Opens the phone's ADB interface just for this read and closes it afterwards, so it doesn't
    /// stop the user's own adb from seeing the phone. The MTP interface is separate and stays open.
    fileprivate nonisolated static func fetchApps(adbInterfaceID: UInt64, serial: String?, context: PhoneStorageContext,
                                                  onApproval: @escaping @Sendable () -> Void,
                                                  onLoading: @escaping @Sendable () -> Void) async -> Result<FetchedApps, Error> {
        #if canImport(IOUSBHost)
        return await Task.detached(priority: .userInitiated) { () -> Result<FetchedApps, Error> in
            do {
                let transport = try IOUSBHostMTPTransport.open(interfaceRegistryID: adbInterfaceID,
                                                               busy: { ADBError.busy(owner: $0) })
                let device = ADBDevice(transport: transport)
                defer { device.close() }
                let signer = try ADBKeyStore.loadOrCreate()
                try device.connect(signer: signer, approvalTimeout: 90,
                                   isCancelled: { Task.isCancelled }, onAwaitingApproval: onApproval)
                onLoading()
                let report = try AndroidAppsLoader.load(shell: device, context: context)
                return .success(FetchedApps(report: report, source: "USB debugging"))
            } catch ADBError.busy(let owner) {
                // An adb server already has the interface; go through it if adb can be found.
                guard let adb = ADBCommandLine.locate() else { return .failure(ADBError.busy(owner: owner)) }
                do {
                    onLoading()
                    let report = try AndroidAppsLoader.load(shell: ADBCommandLine(executable: adb, serial: serial),
                                                            context: context)
                    return .success(FetchedApps(report: report, source: "adb (\(adb.path))"))
                } catch {
                    return .failure(error)
                }
            } catch {
                return .failure(error)
            }
        }.value
        #else
        return .failure(ADBError.debuggingDisabled)
        #endif
    }
}

extension AppModel {
    /// Loads (or with `force`, reloads) the Apps view for a phone.
    func loadPhoneApps(_ phoneKey: String, force: Bool = false) {
        android.loadApps(phoneKey, context: phoneStorageContext(phoneKey), force: force)
    }

    /// Internal storage figures from MTP, plus the scanned total if the phone was scanned, so the
    /// Apps view can explain the used space.
    func phoneStorageContext(_ phoneKey: String) -> PhoneStorageContext {
        guard let phone = android.phone(phoneKey),
              let storage = phone.storages.first(where: { !$0.isRemovable }) ?? phone.storages.first else {
            return PhoneStorageContext()
        }
        let scanned = sessions[phone.ref(for: storage).sessionKey]?.root.map { $0.size(.logical) }
        return PhoneStorageContext(usedBytes: Int64(clamping: storage.usedBytes),
                                   totalBytes: Int64(clamping: storage.maxCapacity),
                                   scannedFilesBytes: scanned)
    }
}
