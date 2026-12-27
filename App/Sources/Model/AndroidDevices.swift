import Foundation
import Combine
import MacDiskMapKit

/// Where a phone scan reads from: one storage (internal or SD card) on one phone.
struct PhoneStorageRef: Hashable, Sendable {
    let phoneKey: String
    let storageID: UInt32

    /// Key for `AppModel.sessions` and `SidebarItem.android`.
    var sessionKey: String { "mtp:\(phoneKey):\(String(storageID, radix: 16))" }
}

enum AndroidPhoneState: Equatable {
    case connecting
    case ready
    /// Android hides storage until the screen is unlocked.
    case locked
    /// Plugged in but charging only (or PTP/MIDI without MTP).
    case notInFileTransfer
    case busy(owner: String?)
    case failed(String)
    /// Let go so another app can use it; click Connect to take it back.
    case released
    /// Unplugged; kept in the sidebar because it has scans.
    case unplugged

    var caption: String {
        switch self {
        case .connecting: return "Connecting…"
        case .ready: return ""
        case .locked: return "Unlock your phone to see its storage"
        case .notInFileTransfer: return "On the phone, tap the USB notification and choose File Transfer"
        case .busy: return "In use by another app"
        case .failed(let message): return message
        case .released: return "Disconnected"
        case .unplugged: return "Not connected · showing last scan"
        }
    }

    var canConnect: Bool {
        switch self {
        case .busy, .failed, .released: return true
        default: return false
        }
    }
}

struct AndroidPhone: Identifiable, Equatable {
    let key: String
    var name: String
    var state: AndroidPhoneState
    var storages: [MTPStorageInfo]
    /// Set when the busy holder is a USB driver (such as Samsung Smart Switch's) rather than an app.
    var heldByDriver = false
    /// Set after the user clicks Try Again or Connect and the phone still couldn't be opened,
    /// so the retry is visible even though the error is the same.
    var retryNote: String?
    /// The phone is in PTP ("Transfer photos") mode, so only photo folders are visible.
    var photosOnly = false

    var id: String { key }

    func ref(for storage: MTPStorageInfo) -> PhoneStorageRef {
        PhoneStorageRef(phoneKey: key, storageID: storage.storageID)
    }
}

/// Connected Android phones: USB hot-plug, the MTP connection to each, and their storages.
@MainActor
final class AndroidDeviceStore: ObservableObject {
    @Published private(set) var phones: [AndroidPhone] = []
    /// The read-only Apps view for each phone (over USB debugging), by phone key. See AndroidApps.swift.
    @Published var apps: [String: PhoneAppsState] = [:]
    /// Uninstall / Clear Data runs from the Apps view, by phone key. See AppRemoval.swift.
    @Published var appRemovals: [String: AppRemovalProgress] = [:]

    /// Whether an unplugged phone should stay listed (it has scans to show). Set by AppModel.
    var keepUnpluggedPhone: @MainActor (String) -> Bool = { _ in false }

    private var candidates: [String: USBPhoneCandidate] = [:]
    private var connections: [String: MTPConnection] = [:]
    /// Interface each connection was opened on, to notice re-enumeration (mode change, replug).
    private var connectedInterface: [String: UInt64] = [:]
    private var connectAttempt: [String: Int] = [:]
    /// Phones whose current connection attempt was started by Try Again or Connect.
    private var userRetries: Set<String> = []
    private var lockPoll: Task<Void, Never>?
    #if canImport(IOUSBHost)
    private var watcher: USBHotPlugWatcher?
    #endif

    /// Starts watching USB. Safe to call more than once.
    func start() {
        #if canImport(IOUSBHost)
        guard watcher == nil else { return }
        let watcher = USBHotPlugWatcher { [weak self] in
            let store = self
            Task { @MainActor in store?.refresh() }
        }
        self.watcher = watcher
        watcher.start()
        #endif
        refresh()
    }

    /// Re-reads the USB device list and connects to newly available phones.
    func refresh() {
        #if canImport(IOUSBHost)
        apply(USBPhoneDirectory.candidates())
        #endif
    }

    func phone(_ key: String) -> AndroidPhone? {
        phones.first { $0.key == key }
    }

    /// The USB device for a phone, while it's plugged in.
    func usbCandidate(_ key: String) -> USBPhoneCandidate? {
        candidates[key]
    }

    func storage(_ ref: PhoneStorageRef) -> MTPStorageInfo? {
        phone(ref.phoneKey)?.storages.first { $0.storageID == ref.storageID }
    }

    /// The open connection and current storage info for a scan, if the phone is ready.
    func scanTarget(for ref: PhoneStorageRef) -> (MTPConnection, MTPStorageInfo)? {
        guard let connection = connections[ref.phoneKey], !connection.isClosed,
              let storage = storage(ref) else { return nil }
        return (connection, storage)
    }

    /// Finds the storage for a session key (`PhoneStorageRef.sessionKey`).
    func ref(forSessionKey key: String) -> PhoneStorageRef? {
        for phone in phones {
            for storage in phone.storages where phone.ref(for: storage).sessionKey == key {
                return phone.ref(for: storage)
            }
        }
        return nil
    }

    // MARK: Connecting

    func connect(_ key: String, userInitiated: Bool = false) {
        guard let candidate = candidates[key] else {
            if userInitiated { update(key) { $0.retryNote = "Couldn't try again: the phone isn't plugged in." } }
            return
        }
        guard let interfaceID = candidate.mtpInterfaceRegistryID else {
            update(key) {
                $0.state = .notInFileTransfer
                $0.retryNote = userInitiated ? "Checked again: the phone still isn't offering File Transfer." : nil
            }
            return
        }
        disconnect(key)
        let attempt = (connectAttempt[key] ?? 0) + 1
        connectAttempt[key] = attempt
        connectedInterface[key] = interfaceID
        if userInitiated { userRetries.insert(key) } else { userRetries.remove(key) }
        update(key) {
            $0.state = .connecting
            $0.retryNote = nil
        }

        Task { @MainActor [weak self] in
            let outcome = await Self.open(interfaceID: interfaceID, label: "MacDiskMap.MTP.\(key)")
            self?.finishConnect(key, attempt: attempt, outcome: outcome)
        }
    }

    /// Closes the connection so another app (Android File Transfer, OpenMTP) can use the phone.
    func release(_ key: String) {
        disconnect(key)
        connectAttempt[key, default: 0] += 1
        update(key) { $0.state = .released }
    }

    /// Drops a phone that is no longer plugged in.
    func forget(_ key: String) {
        disconnect(key)
        apps[key] = nil
        phones.removeAll { $0.key == key && $0.state == .unplugged }
    }

    /// Re-reads capacity, for example after a scan.
    func refreshStorages(_ key: String) {
        guard let connection = connections[key] else { return }
        Task { @MainActor [weak self] in
            guard let storages = try? await connection.storages() else { return }
            self?.applyStorages(storages, key: key, connection: connection)
        }
    }

    private struct Opened: Sendable {
        let connection: MTPConnection
        let info: MTPDeviceInfo
        let storages: [MTPStorageInfo]
    }

    private nonisolated static func open(interfaceID: UInt64, label: String) async -> Result<Opened, Error> {
        #if canImport(IOUSBHost)
        do {
            // Opening the interface is a blocking IOKit call; keep it off the main thread.
            let connection = try await Task.detached(priority: .userInitiated) {
                MTPConnection(transport: try IOUSBHostMTPTransport.open(interfaceRegistryID: interfaceID), label: label)
            }.value
            do {
                let (info, storages) = try await connection.open()
                return .success(Opened(connection: connection, info: info, storages: storages))
            } catch {
                connection.close()
                return .failure(error)
            }
        } catch {
            return .failure(error)
        }
        #else
        return .failure(MTPError.interfaceNotFound)
        #endif
    }

    private func finishConnect(_ key: String, attempt: Int, outcome: Result<Opened, Error>) {
        guard connectAttempt[key] == attempt, candidates[key] != nil else {
            if case .success(let opened) = outcome { opened.connection.close() } // superseded or unplugged
            userRetries.remove(key)
            return
        }
        switch outcome {
        case .success(let opened):
            connections[key] = opened.connection
            update(key) {
                let name = opened.info.displayName
                if !name.isEmpty { $0.name = name }
                $0.photosOnly = !opened.info.isMTP
            }
            userRetries.remove(key)
            update(key) { $0.retryNote = nil; $0.heldByDriver = false }
            applyStorages(opened.storages, key: key, connection: opened.connection)
        case .failure(let error):
            connectedInterface[key] = nil
            let state: AndroidPhoneState
            var driver = false
            switch error as? MTPError {
            case .deviceBusy(let owner)?: state = .busy(owner: owner)
            case .deviceHeldByDriver(let owner)?:
                state = .busy(owner: owner)
                driver = true
            case .interfaceNotFound?: state = .notInFileTransfer
            default: state = .failed(error.localizedDescription)
            }
            let retried = userRetries.remove(key) != nil
            update(key) {
                $0.state = state
                $0.heldByDriver = driver
                $0.retryNote = retried ? Self.retryNote(for: state) : nil
            }
        }
    }

    static func retryNote(for state: AndroidPhoneState, at date: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .standard)
        switch state {
        case .busy, .failed, .notInFileTransfer:
            return "Tried again at \(time). The phone still couldn't be opened."
        default:
            return "Tried again at \(time)."
        }
    }

    private func applyStorages(_ storages: [MTPStorageInfo], key: String, connection: MTPConnection) {
        guard connections[key] === connection else { return }
        update(key) {
            if storages.isEmpty {
                $0.state = .locked
            } else {
                $0.storages = storages
                $0.state = .ready
            }
        }
        if storages.isEmpty { startLockPoll() }
    }

    private func disconnect(_ key: String) {
        connections[key]?.close()
        connections[key] = nil
        connectedInterface[key] = nil
    }

    // MARK: Hot-plug

    private func apply(_ found: [USBPhoneCandidate]) {
        let foundKeys = Set(found.map(\.key))
        for key in candidates.keys where !foundKeys.contains(key) {
            disconnect(key)
            connectAttempt[key, default: 0] += 1
        }
        candidates = Dictionary(found.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        // USB debugging was just turned on: let the Apps view try again.
        for (key, state) in apps where state.phase == .debuggingOff && candidates[key]?.adbInterfaceRegistryID != nil {
            apps[key]?.phase = .idle
        }

        var updated: [AndroidPhone] = phones.compactMap { phone in
            if foundKeys.contains(phone.key) { return phone }
            guard keepUnpluggedPhone(phone.key) || apps[phone.key]?.report != nil else { return nil }
            var gone = phone
            gone.state = .unplugged
            return gone
        }
        var toConnect: [String] = []
        for candidate in found {
            let key = candidate.key
            if !updated.contains(where: { $0.key == key }) {
                updated.append(AndroidPhone(key: key, name: candidate.displayName, state: .connecting, storages: []))
            }
            guard let index = updated.firstIndex(where: { $0.key == key }) else { continue }
            guard let interfaceID = candidate.mtpInterfaceRegistryID else {
                disconnect(key)
                updated[index].state = .notInFileTransfer
                continue
            }
            let isNewInterface = connectedInterface[key] != interfaceID
            switch updated[index].state {
            case .released:
                continue // the user let go of it; wait for Connect
            case .busy, .failed:
                if isNewInterface { toConnect.append(key) } // replugged or changed mode: try again once
            case .connecting where !isNewInterface:
                continue // already opening this interface
            default:
                if isNewInterface || connections[key]?.isClosed ?? true { toConnect.append(key) }
            }
        }
        phones = updated
        for key in toConnect { connect(key) }
    }

    // MARK: Locked phones

    /// While a phone is locked, asks every 3 s whether its storage has appeared.
    private func startLockPoll() {
        guard lockPoll == nil else { return }
        lockPoll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let store = self, await store.pollLockedPhones() else { break }
            }
            self?.lockPoll = nil
        }
    }

    /// Returns true while any phone is still locked.
    private func pollLockedPhones() async -> Bool {
        for key in phones.filter({ $0.state == .locked }).map(\.key) {
            guard let connection = connections[key] else { continue }
            do {
                let storages = try await connection.storages()
                if !storages.isEmpty { applyStorages(storages, key: key, connection: connection) }
            } catch {
                guard connections[key] === connection, connection.isClosed else { continue }
                connections[key] = nil
                connectedInterface[key] = nil
                update(key) { $0.state = .failed(error.localizedDescription) }
            }
        }
        return phones.contains { $0.state == .locked }
    }

    private func update(_ key: String, _ change: (inout AndroidPhone) -> Void) {
        guard let index = phones.firstIndex(where: { $0.key == key }) else { return }
        var phone = phones[index]
        change(&phone)
        if phone != phones[index] { phones[index] = phone }
    }
}
