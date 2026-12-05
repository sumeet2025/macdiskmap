import Foundation
import Combine
import MacDiskMapKit

enum IOSDeviceState: Equatable {
    case connecting
    case ready
    /// No pairing yet, or "Trust This Computer?" is showing.
    case needsTrust
    /// Someone tapped Don't Trust.
    case denied
    case locked
    case busy
    case failed(String)
    /// Unplugged; kept in the sidebar because it has a scan or an app list.
    case unplugged

    var caption: String {
        switch self {
        case .connecting: return "Connecting…"
        case .ready: return ""
        case .needsTrust: return "Unlock your iPhone and tap Trust"
        case .denied: return "This Mac isn't trusted"
        case .locked: return "Unlock your iPhone"
        case .busy: return "The iPhone refused the connection"
        case .failed(let message): return message
        case .unplugged: return "Not connected · showing last results"
        }
    }

    var isWarning: Bool {
        switch self {
        case .needsTrust, .denied, .locked, .busy, .failed: return true
        default: return false
        }
    }

    /// States that clear up on their own once the user acts on the device.
    var shouldPoll: Bool {
        switch self {
        case .needsTrust, .locked, .busy: return true
        default: return false
        }
    }

    /// The message keeps IOSStepError's "(Step: …)" so a screenshot shows where it failed.
    init(error: Error) {
        switch error.iosDeviceError {
        case let deviceError?:
            switch deviceError {
            case .noPairRecord, .pairingPending, .invalidHostID: self = .needsTrust
            case .pairingDenied: self = .denied
            case .locked: self = .locked
            case .connectionRefused: self = .busy
            default: self = .failed(error.localizedDescription)
            }
        default:
            self = .failed(error.localizedDescription)
        }
    }
}

struct IOSDeviceEntry: Identifiable, Equatable {
    let udid: String
    /// usbmuxd's ID for the current connection; changes on every replug.
    var muxID: Int?
    var name: String
    var productType: String?
    var osVersion: String?
    var deviceClass: String?
    var state: IOSDeviceState
    var usage: IOSDiskUsage?
    var readAt: Date?
    /// "USB" or "libimobiledevice (/opt/homebrew/bin)".
    var source: String?

    var id: String { udid }
    var isConnected: Bool { state != .unplugged }
    var cameraSessionKey: String { Self.cameraSessionKey(udid) }
    var symbolName: String { deviceClass == "iPad" ? "ipad" : "iphone" }
    var kindName: String { deviceClass ?? "iPhone" }

    static func cameraSessionKey(_ udid: String) -> String { "ios:\(udid):dcim" }
}

enum IOSAppsPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)

    var isWorking: Bool { self == .loading }
}

struct IOSAppsState {
    var phase: IOSAppsPhase = .idle
    /// The last list, kept while reloading and after unplugging.
    var apps: [IOSApp]?
    var loadedAt: Date?
    var source: String?
    var attempt = 0
    /// A forced reload was asked for while one was running; run it when that one ends.
    var reloadQueued = false
}

/// iPhones and iPads connected over USB, found through macOS's usbmuxd. Read-only, except for uninstalling apps the user picks (AppRemoval.swift).
@MainActor
final class IOSDeviceStore: ObservableObject {
    @Published private(set) var devices: [IOSDeviceEntry] = []
    @Published private(set) var apps: [String: IOSAppsState] = [:]
    /// Uninstall runs from the Apps view, by UDID. See AppRemoval.swift.
    @Published var appRemovals: [String: AppRemovalProgress] = [:]
    /// Set when usbmuxd can't be reached at all.
    @Published private(set) var serviceProblem: String?

    /// Whether an unplugged device should stay listed (it has a scan). Set by AppModel.
    var keepUnpluggedDevice: @MainActor (String) -> Bool = { _ in false }

    let service = IOSDeviceService()
    private var watcher: USBMuxWatcher?
    private var connectAttempt: [String: Int] = [:]
    private var poll: Task<Void, Never>?

    func device(_ udid: String) -> IOSDeviceEntry? { devices.first { $0.udid == udid } }

    func device(forCameraSessionKey key: String) -> IOSDeviceEntry? {
        devices.first { $0.cameraSessionKey == key }
    }

    func appsState(_ udid: String) -> IOSAppsState { apps[udid] ?? IOSAppsState() }

    /// Starts watching usbmuxd. Safe to call more than once.
    func start() {
        guard watcher == nil else { return }
        let watcher = USBMuxWatcher(onFailure: { [weak self] error in
            let store = self
            let message = error.localizedDescription
            Task { @MainActor in store?.serviceProblem = message }
        }, onEvent: { [weak self] event in
            let store = self
            Task { @MainActor in store?.handle(event) }
        })
        self.watcher = watcher
        watcher.start()
    }

    private func handle(_ event: USBMuxEvent) {
        serviceProblem = nil
        switch event {
        case .attached(let device):
            guard device.isUSB else { return }
            attach(device)
        case .detached(let muxID):
            guard let entry = devices.first(where: { $0.muxID == muxID }) else { return }
            detach(entry.udid)
        case .paired(let muxID):
            if let entry = devices.first(where: { $0.muxID == muxID }) { connect(entry.udid) }
        }
    }

    private func attach(_ device: USBMuxDevice) {
        if let index = devices.firstIndex(where: { $0.udid == device.udid }) {
            let wasConnected = devices[index].isConnected && devices[index].muxID == device.deviceID
            devices[index].muxID = device.deviceID
            if wasConnected && devices[index].state == .ready { return }
            if devices[index].state == .unplugged { devices[index].state = .connecting }
        } else {
            devices.append(IOSDeviceEntry(udid: device.udid, muxID: device.deviceID, name: "iPhone", state: .connecting))
        }
        connect(device.udid)
    }

    private func detach(_ udid: String) {
        connectAttempt[udid, default: 0] += 1 // drop answers from a read still in flight
        if keepUnpluggedDevice(udid) || appsState(udid).apps != nil {
            update(udid) {
                $0.state = .unplugged
                $0.muxID = nil
            }
        } else {
            devices.removeAll { $0.udid == udid }
            apps[udid] = nil
        }
    }

    /// Lists devices again (sidebar refresh) and retries any that need attention.
    func refresh() {
        let service = self.service
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[USBMuxDevice], Error> in
                Result { try service.listDevices() }
            }.value
            self?.applyList(result)
        }
    }

    private func applyList(_ result: Result<[USBMuxDevice], Error>) {
        switch result {
        case .failure(let error):
            serviceProblem = error.localizedDescription
        case .success(let list):
            serviceProblem = nil
            let usb = list.filter(\.isUSB)
            for entry in devices where entry.isConnected && !usb.contains(where: { $0.udid == entry.udid }) {
                detach(entry.udid)
            }
            for device in usb {
                if let entry = self.device(device.udid), entry.isConnected, entry.state == .ready, entry.muxID == device.deviceID {
                    continue
                }
                attach(device)
            }
        }
    }

    /// Reads name, model and storage. Keeps showing the last figures while it works.
    func connect(_ udid: String) {
        guard let entry = device(udid), entry.isConnected else { return }
        connectAttempt[udid, default: 0] += 1
        let attempt = connectAttempt[udid] ?? 0
        if entry.state != .ready { update(udid) { $0.state = .connecting } }
        let service = self.service
        Task { @MainActor [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<(IOSDeviceOverview, String), Error> in
                Result { try IOSDeviceReader.overview(udid: udid, service: service) }
            }.value
            self?.finishConnect(udid, attempt: attempt, outcome: outcome)
        }
    }

    private func finishConnect(_ udid: String, attempt: Int, outcome: Result<(IOSDeviceOverview, String), Error>) {
        guard connectAttempt[udid] == attempt, let entry = device(udid), entry.isConnected else { return }
        switch outcome {
        case .success(let (overview, source)):
            update(udid) {
                $0.name = overview.name
                $0.productType = overview.productType
                $0.osVersion = overview.productVersion
                $0.deviceClass = overview.deviceClass
                $0.usage = overview.usage
                $0.readAt = Date()
                $0.source = source
                $0.state = .ready
            }
        case .failure(let error):
            if error.iosDeviceError == .notConnected {
                detach(udid)
                return
            }
            update(udid) { $0.state = IOSDeviceState(error: error) }
            startPolling()
        }
    }

    /// While a device waits for Trust or an unlock, tries again every 3 s.
    private func startPolling() {
        guard poll == nil else { return }
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let store = self else { break }
                let waiting = store.devices.filter { $0.state.shouldPoll }.map(\.udid)
                if waiting.isEmpty { break }
                for udid in waiting { store.connect(udid) }
            }
            self?.poll = nil
        }
    }

    /// Reads the app list (or with `force`, reads it again).
    func loadApps(_ udid: String, force: Bool = false) {
        var state = appsState(udid)
        if state.phase.isWorking {
            // A read that started before an uninstall may still list the removed apps.
            if force {
                state.reloadQueued = true
                apps[udid] = state
            }
            return
        }
        state.reloadQueued = false
        if state.phase == .loaded && !force { return }
        guard let entry = device(udid), entry.isConnected else {
            if state.apps == nil { state.phase = .failed("Connect the iPhone with a cable to see its apps.") }
            apps[udid] = state
            return
        }
        guard entry.state == .ready || entry.state == .connecting else {
            state.phase = .failed(entry.state.caption)
            apps[udid] = state
            return
        }
        state.attempt += 1
        let attempt = state.attempt
        state.phase = .loading
        apps[udid] = state
        let service = self.service
        Task { @MainActor [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<([IOSApp], String), Error> in
                Result { try IOSDeviceReader.apps(udid: udid, service: service) }
            }.value
            self?.finishApps(udid, attempt: attempt, outcome: outcome)
        }
    }

    private func finishApps(_ udid: String, attempt: Int, outcome: Result<([IOSApp], String), Error>) {
        guard var state = apps[udid], state.attempt == attempt else { return }
        switch outcome {
        case .success(let (list, source)):
            state.phase = .loaded
            state.apps = list
            state.loadedAt = Date()
            state.source = source
        case .failure(let error):
            state.phase = .failed(error.localizedDescription)
            if let deviceError = error.iosDeviceError,
               deviceError.needsTrust || deviceError == .locked || deviceError == .pairingDenied {
                update(udid) { $0.state = IOSDeviceState(error: error) }
                startPolling()
            }
        }
        let reload = state.reloadQueued
        state.reloadQueued = false
        apps[udid] = state
        if reload { loadApps(udid, force: true) }
    }

    /// Takes uninstalled apps out of the list straight away, before the reload confirms it.
    func removeAppsFromList(_ udid: String, bundleIDs: Set<String>) {
        guard var state = apps[udid], let list = state.apps else { return }
        state.apps = list.filter { !bundleIDs.contains($0.bundleID) }
        apps[udid] = state
    }

    /// Forgets an unplugged device.
    func forget(_ udid: String) {
        devices.removeAll { $0.udid == udid && !$0.isConnected }
        apps[udid] = nil
    }

    private func update(_ udid: String, _ change: (inout IOSDeviceEntry) -> Void) {
        guard let index = devices.firstIndex(where: { $0.udid == udid }) else { return }
        var entry = devices[index]
        change(&entry)
        if entry != devices[index] { devices[index] = entry }
    }

    /// Scans the Camera Roll off the main thread; cancelling the calling task stops the scan.
    nonisolated static func scanCameraRoll(service: IOSDeviceService, udid: String, rootURL: URL,
                                           progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        let flag = IOSCancelFlag()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try service.scanCameraRoll(udid: udid, rootURL: rootURL, isCancelled: { flag.isCancelled },
                                           progress: { progress($0) })
            }.value
        } onCancel: {
            flag.cancel()
        }
    }
}

extension AppModel {
    var isShowingIOS: Bool { currentSession?.iosDeviceID != nil }

    /// Storage breakdown for a device, using the app list and Camera Roll scan when there are any.
    func iosStorageReport(_ udid: String) -> IOSStorageReport? {
        guard let usage = ios.device(udid)?.usage else { return nil }
        let cameraRoll = sessions[IOSDeviceEntry.cameraSessionKey(udid)]?.root?.size(.allocated)
        return IOSStorageReport.build(usage: usage, apps: ios.appsState(udid).apps, cameraRollBytes: cameraRoll)
    }
}
