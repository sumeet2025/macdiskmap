import Foundation
import MacDiskMapKit

/// Uninstall (iPhone and Android) and Clear Data (Android) from the Apps views. These are the
/// only actions in MacDiskMap that change anything on an iPhone, and they only ever touch
/// user-installed apps the user picked and confirmed.
enum AppRemovalAction: Equatable {
    case uninstall
    case clearData

    var title: String { self == .uninstall ? "Uninstall" : "Clear Data" }
    var progressVerb: String { self == .uninstall ? "Uninstalling" : "Clearing data of" }
    var doneVerb: String { self == .uninstall ? "Uninstalled" : "Cleared data of" }

    var androidAction: AndroidAppAction { self == .uninstall ? .uninstall : .clearData }
}

struct AppRemovalItem: Identifiable, Equatable, Sendable {
    let id: String // bundle ID or package name
    let name: String
    let bytes: Int64
}

struct AppRemovalFailure: Identifiable, Equatable {
    let id: String
    let name: String
    let message: String
}

/// What the confirmation sheet shows before anything runs.
struct PendingAppRemoval: Identifiable {
    let id = UUID()
    let action: AppRemovalAction
    let items: [AppRemovalItem]
    /// Selected built-in/system apps that were left out.
    let skippedSystemApps: Int

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

struct AppRemovalProgress: Equatable {
    let action: AppRemovalAction
    let items: [AppRemovalItem]
    var completed = 0
    var current: String?
    var failures: [AppRemovalFailure] = []
    var finished = false
    /// Set when the run stopped early (device unplugged, connection lost).
    var abortMessage: String?

    var succeeded: Int { completed - failures.count }
    var isRunning: Bool { !finished }
}

/// Progress from a background removal run, delivered in order.
private enum RemovalEvent: Sendable {
    case started(Int)
    case finished(Int, String?)
    case aborted(String)
}

// MARK: - iPhone

extension IOSDeviceStore {
    /// Uninstalls the given user apps one after another, each on a fresh installation_proxy
    /// connection, then reads the app list and the overview again.
    func uninstallApps(_ udid: String, items: [AppRemovalItem]) {
        guard !items.isEmpty, appRemovals[udid]?.isRunning != true, device(udid)?.isConnected == true else { return }
        appRemovals[udid] = AppRemovalProgress(action: .uninstall, items: items)
        let source = appsState(udid).source
        let viaTools = source != nil && source != IOSDeviceReader.nativeSource
        let service = self.service
        Task { @MainActor [weak self] in
            for (index, item) in items.enumerated() {
                self?.updateRemoval(udid) { $0.current = item.name }
                let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                    Result { try IOSDeviceReader.uninstall(udid: udid, bundleID: item.id, viaTools: viaTools, service: service) }
                }.value
                guard let store = self else { return }
                var stop: String?
                store.updateRemoval(udid) { progress in
                    progress.completed = index + 1
                    if case .failure(let error) = outcome {
                        progress.failures.append(AppRemovalFailure(id: item.id, name: item.name, message: error.localizedDescription))
                        if let deviceError = error.iosDeviceError,
                           deviceError == .notConnected || deviceError == .locked || deviceError == .connectionClosed || deviceError.needsTrust {
                            stop = error.localizedDescription
                        }
                    }
                }
                if case .success = outcome {
                    store.removeAppsFromList(udid, bundleIDs: [item.id])
                }
                if let stop {
                    store.updateRemoval(udid) { $0.abortMessage = stop }
                    break
                }
            }
            self?.updateRemoval(udid) {
                $0.finished = true
                $0.current = nil
            }
            self?.loadApps(udid, force: true)
            self?.connect(udid)
        }
    }

    func dismissRemoval(_ udid: String) {
        if appRemovals[udid]?.finished == true { appRemovals[udid] = nil }
    }

    fileprivate func updateRemoval(_ udid: String, _ change: (inout AppRemovalProgress) -> Void) {
        guard var progress = appRemovals[udid] else { return }
        change(&progress)
        appRemovals[udid] = progress
    }
}

// MARK: - Android

extension AndroidDeviceStore {
    /// Runs `pm uninstall` or `pm clear` for each package over one USB debugging connection (or
    /// through an adb server that holds the phone), then calls `onFinished` to reload.
    func runAppRemoval(_ key: String, action: AppRemovalAction, items: [AppRemovalItem],
                       onFinished: @escaping @MainActor () -> Void) {
        guard !items.isEmpty, appRemovals[key]?.isRunning != true else { return }
        var progress = AppRemovalProgress(action: action, items: items)
        guard let candidate = usbCandidate(key), let adbInterface = candidate.adbInterfaceRegistryID else {
            progress.finished = true
            progress.abortMessage = "Connect the phone with USB debugging on to change its apps."
            appRemovals[key] = progress
            return
        }
        appRemovals[key] = progress
        let serial = candidate.serialNumber
        let packages = items.map(\.id)
        let androidAction = action.androidAction
        let (stream, continuation) = AsyncStream<RemovalEvent>.makeStream()
        Task.detached(priority: .userInitiated) {
            Self.performRemoval(adbInterfaceID: adbInterface, serial: serial, packages: packages,
                                action: androidAction, continuation: continuation)
            continuation.finish()
        }
        Task { @MainActor [weak self] in
            for await event in stream {
                guard let store = self else { continue }
                var removed: Set<String> = []
                store.updateRemoval(key) { progress in
                    switch event {
                    case .started(let index):
                        progress.current = progress.items[index].name
                    case .finished(let index, let message):
                        progress.completed = index + 1
                        let item = progress.items[index]
                        if let message {
                            progress.failures.append(AppRemovalFailure(id: item.id, name: item.name, message: message))
                        } else if progress.action == .uninstall {
                            removed.insert(item.id)
                        }
                    case .aborted(let message):
                        progress.abortMessage = message
                    }
                }
                if !removed.isEmpty { store.removeAppsFromReport(key, packages: removed) }
            }
            self?.updateRemoval(key) {
                $0.finished = true
                $0.current = nil
            }
            onFinished()
        }
    }

    func dismissRemoval(_ key: String) {
        if appRemovals[key]?.finished == true { appRemovals[key] = nil }
    }

    /// Takes uninstalled apps out of the table straight away, before the reload confirms it.
    func removeAppsFromReport(_ key: String, packages: Set<String>) {
        guard var state = apps[key], var report = state.report else { return }
        report.apps.removeAll { packages.contains($0.packageName) }
        state.report = report
        apps[key] = state
    }

    fileprivate func updateRemoval(_ key: String, _ change: (inout AppRemovalProgress) -> Void) {
        guard var progress = appRemovals[key] else { return }
        change(&progress)
        appRemovals[key] = progress
    }

    fileprivate nonisolated static func performRemoval(adbInterfaceID: UInt64, serial: String?, packages: [String],
                                                       action: AndroidAppAction,
                                                       continuation: AsyncStream<RemovalEvent>.Continuation) {
        #if canImport(IOUSBHost)
        // Same connection order as reading the apps: our own USB debugging connection, or the
        // installed adb if an adb server already holds the phone.
        let shell: ADBShell
        var device: ADBDevice?
        do {
            do {
                let transport = try IOUSBHostMTPTransport.open(interfaceRegistryID: adbInterfaceID,
                                                               busy: { ADBError.busy(owner: $0) })
                let opened = ADBDevice(transport: transport)
                device = opened
                try opened.connect(signer: try ADBKeyStore.loadOrCreate(), approvalTimeout: 90)
                shell = opened
            } catch ADBError.busy(let owner) {
                device?.close()
                device = nil
                guard let adb = ADBCommandLine.locate() else { throw ADBError.busy(owner: owner) }
                shell = ADBCommandLine(executable: adb, serial: serial)
            }
        } catch {
            device?.close()
            continuation.yield(.aborted(error.localizedDescription))
            return
        }
        defer { device?.close() }
        for (index, package) in packages.enumerated() {
            continuation.yield(.started(index))
            do {
                try AndroidAppActions.perform(action, package: package, shell: shell)
                continuation.yield(.finished(index, nil))
            } catch let error as ADBError {
                // The connection itself failed: stop rather than report every remaining app.
                continuation.yield(.finished(index, error.localizedDescription))
                continuation.yield(.aborted(error.localizedDescription))
                return
            } catch {
                continuation.yield(.finished(index, error.localizedDescription))
            }
        }
        #else
        continuation.yield(.aborted(ADBError.debuggingDisabled.localizedDescription))
        #endif
    }
}
