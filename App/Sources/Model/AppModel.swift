import Foundation
import SwiftUI
import AppKit
import MacDiskMapKit
import Combine

enum ScanPhase: Equatable {
    case idle
    case scanning
    case finished
    case cancelled
    case failed(String)
}

/// Sidebar selection.
enum SidebarItem: Hashable {
    case volume(String) // volume path
    case folder(String) // chosen folder path
    case compare(UUID)  // a folder comparison
    case android(String) // phone storage, by PhoneStorageRef.sessionKey
    case androidApps(String) // a phone's Apps view (USB debugging), by phone key
    case androidPhone(String) // the phone row itself: connection state and help, by phone key
    case iosDevice(String) // an iPhone/iPad's storage overview, by UDID
    case iosApps(String) // an iPhone/iPad's Apps view, by UDID
    case iosCamera(String) // an iPhone/iPad's Camera Roll scan, by IOSDeviceEntry.cameraSessionKey
    case vault // deleted items waiting to be purged

    var scanPath: String? {
        switch self {
        case .volume(let path), .folder(let path): return path
        case .compare, .android, .androidApps, .androidPhone, .iosDevice, .iosApps, .iosCamera, .vault: return nil
        }
    }

    /// Key into `AppModel.sessions`.
    var sessionKey: String? {
        switch self {
        case .volume(let path), .folder(let path): return URL(fileURLWithPath: path).standardizedFileURL.path // AppModel.key(forPath:)
        case .android(let key), .iosCamera(let key): return key
        case .compare, .androidApps, .androidPhone, .iosDevice, .iosApps, .vault: return nil
        }
    }
}

/// What the detail area shows.
enum DetailMode: Equatable {
    case browse
    case compare(UUID)
    case androidApps(String) // phone key
    case androidPhone(String) // phone key
    case iosOverview(String) // UDID
    case iosApps(String) // UDID
    case vault
    case duplicates(String) // scan session key
}

@MainActor
final class AppModel: ObservableObject {
    @Published var volumes: [VolumeInfo] = []
    @Published var chosenFolders: [URL] = []
    @Published var sidebarSelection: SidebarItem?

    @Published private(set) var detailMode: DetailMode = .browse

    /// Completed and in-progress scans, keyed by standardized root path.
    @Published private(set) var sessions: [String: ScanSession] = [:]
    /// Comparisons, keyed by id.
    @Published private(set) var comparisons: [UUID: CompareSession] = [:]
    @Published private(set) var comparisonOrder: [UUID] = []

    @Published var sizeMode: SizeMode = .allocated {
        didSet {
            guard sizeMode != oldValue else { return }
            Task { @MainActor in self.resortAll() }
        }
    }
    @Published var sort = FileNodeSort(field: .size, ascending: false) {
        didSet {
            guard sort != oldValue else { return }
            Task { @MainActor in self.resortAll() }
        }
    }

    @Published var pendingBrowseDeletion: DeletionPlan?
    @Published var browseDeletionRunning = false
    /// How the delete being confirmed removes Mac items. Reset to the vault for every new delete.
    @Published var deletionMode: DeletionMode = .vault
    /// Offered right after a delete into the vault.
    @Published var undoDeletion: UndoDeletion?
    @Published var showingUnreadablePaths = false

    @Published var fullDiskAccessGranted = true
    /// Mounted read-only disk images are hidden from the sidebar unless this is on.
    @Published var showDiskImages = AppModel.readShowDiskImages() {
        didSet { UserDefaults.standard.set(showDiskImages, forKey: AppModel.showDiskImagesKey) }
    }

    var diskImageVolumes: [VolumeInfo] { volumes.filter(\.isDiskImage) }

    /// Red, amber and green dots in the tree and treemap.
    @Published var showsSafetyColours = UserDefaults.standard.object(forKey: AppModel.showsSafetyColoursKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsSafetyColours, forKey: AppModel.showsSafetyColoursKey) }
    }
    private static let showsSafetyColoursKey = "MacDiskMap.showsSafetyColours"
    /// Built-in rules for what's safe to delete.
    let safety = SafetyClassifier()
    /// Duplicate searches, by scan session key.
    @Published private(set) var duplicateStores: [String: DuplicatesStore] = [:]
    /// A sidebar folder or drive whose duplicate search should open once its scan has finished.
    private var pendingDuplicatesKey: String?
    private var duplicateObservers: [String: AnyCancellable] = [:]

    private static let showDiskImagesKey = "MacDiskMap.showDiskImages"
    private static let legacyShowDiskImagesKey = "SpaceMap.showDiskImages"
    private let chosenFoldersDefaultsKey = "MacDiskMap.chosenFolders"
    private let legacyChosenFoldersKey = "SpaceMap.chosenFolders"
    private var sessionObservers: [String: AnyCancellable] = [:]
    private var comparisonObservers: [UUID: AnyCancellable] = [:]

    /// Android phones connected over USB (MTP).
    let android: AndroidDeviceStore
    private var androidObserver: AnyCancellable?
    /// iPhones and iPads connected over USB (usbmuxd). Read-only.
    let ios: IOSDeviceStore
    private var iosObserver: AnyCancellable?
    /// Deleted Mac items, kept for a while so they can be put back.
    let vault: VaultStore
    private var vaultObserver: AnyCancellable?

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: chosenFoldersDefaultsKey)
            ?? UserDefaults.standard.stringArray(forKey: legacyChosenFoldersKey)
            ?? []
        if UserDefaults.standard.stringArray(forKey: chosenFoldersDefaultsKey) == nil,
           UserDefaults.standard.stringArray(forKey: legacyChosenFoldersKey) != nil {
            UserDefaults.standard.set(saved, forKey: chosenFoldersDefaultsKey)
        }
        chosenFolders = saved.map { URL(fileURLWithPath: $0, isDirectory: true) }
        android = AndroidDeviceStore()
        ios = IOSDeviceStore()
        vault = VaultStore()
        vaultObserver = vault.objectWillChange
            .sink { [weak self] _ in
                let model = self
                Task { @MainActor in
                    model?.objectWillChange.send()
                }
            }
        androidObserver = android.objectWillChange
            .sink { [weak self] _ in
                let model = self
                // Main queue rather than a Swift concurrency task, so this still runs promptly
                // when the cooperative thread pool is busy, and still defers to the next
                // run-loop turn if the change happens during a view update.
                DispatchQueue.main.async {
                    model?.objectWillChange.send()
                }
            }
        android.keepUnpluggedPhone = { [weak self] phoneKey in
            self?.sessions.keys.contains { $0.hasPrefix("mtp:\(phoneKey):") } ?? false
        }
        iosObserver = ios.objectWillChange
            .sink { [weak self] _ in
                let model = self
                // Main queue rather than a Swift concurrency task, so this still runs promptly
                // when the cooperative thread pool is busy, and still defers to the next
                // run-loop turn if the change happens during a view update.
                DispatchQueue.main.async {
                    model?.objectWillChange.send()
                }
            }
        ios.keepUnpluggedDevice = { [weak self] udid in
            self?.sessions[IOSDeviceEntry.cameraSessionKey(udid)] != nil
        }
    }

    // MARK: Current browse session

    var currentSession: ScanSession? {
        guard let key = sidebarSelection?.sessionKey else { return nil }
        return sessions[key]
    }

    private static func readShowDiskImages() -> Bool {
        if UserDefaults.standard.object(forKey: showDiskImagesKey) != nil {
            return UserDefaults.standard.bool(forKey: showDiskImagesKey)
        }
        return UserDefaults.standard.bool(forKey: legacyShowDiskImagesKey)
    }

    static func key(forPath path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func pathIsInside(_ path: String, root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        if path == root { return true }
        return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func key(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    var root: FileNode? { currentSession?.root }
    var focus: FileNode? { currentSession?.focus }
    var selectedNode: FileNode? { currentSession?.selectedNode }
    var isScanning: Bool { currentSession?.isScanning ?? false }

    /// Selection of the current browse session (proxy so views can bind to the model).
    var selectedIDs: Set<String> {
        get { currentSession?.selectedIDs ?? [] }
        set {
            guard let session = currentSession, session.selectedIDs != newValue else { return }
            // Don't publish on AppModel here: a Table binding can write this during a view update.
            session.selectedIDs = newValue
        }
    }

    var treeRevision: Int { currentSession?.treeRevision ?? 0 }

    /// Root of the scan shown in the detail area (browse mode only).
    var scanRoot: URL? { currentSession?.url }
    var phase: ScanPhase { currentSession?.phase ?? .idle }
    var result: ScanResult? { currentSession?.result }
    var progress: ScanProgress { currentSession?.progress ?? ScanProgress() }
    var scanStartedAt: Date? { currentSession?.scanStartedAt }

    /// The mounted volume that contains the current scan root (longest matching mount path).
    var currentVolume: VolumeInfo? {
        guard let root = scanRoot, root.isFileURL else { return nil }
        let path = root.standardizedFileURL.path
        return volumes
            .filter { Self.pathIsInside(path, root: $0.url.standardizedFileURL.path) }
            .max { $0.url.path.count < $1.url.path.count }
    }

    /// True when the current scan is a whole mounted volume, not a folder on it.
    /// Only then can the scanned total be compared with the volume's used space.
    var scanIsWholeVolume: Bool {
        guard let root = scanRoot, root.isFileURL, let volume = currentVolume else { return false }
        return Self.isVolumeRoot(root, of: volume)
    }

    /// A scan root is the volume itself when it is the volume's mount point. The startup disk can
    /// also be reached as `/System/Volumes/Data`, or through a symlink such as `/Volumes/Macintosh HD`.
    static func isVolumeRoot(_ root: URL, of volume: VolumeInfo) -> Bool {
        let mount = volume.url.standardizedFileURL.path
        var candidates: Set<String> = [mount, volume.url.resolvingSymlinksInPath().standardizedFileURL.path]
        // Firmlinks.dataVolumeRoot is internal to MacDiskMapKit, so the path is written here.
        let dataVolumeRoot = "/System/Volumes/Data"
        if volume.isRootFileSystem || mount == "/" || mount == dataVolumeRoot {
            candidates.insert("/")
            candidates.insert(dataVolumeRoot)
        }
        let paths = [root.standardizedFileURL.path, root.resolvingSymlinksInPath().standardizedFileURL.path]
        return paths.contains { candidates.contains($0) }
    }

    // MARK: Volumes

    func refreshVolumes() {
        volumes = VolumeLister.mountedVolumes()
        fullDiskAccessGranted = FullDiskAccess.isGranted()
    }

    // MARK: Sidebar

    /// Called when the sidebar selection changes. Shows a cached scan if there is one,
    /// otherwise starts a scan. Never restarts a scan that is already running or finished.
    func sidebarSelectionChanged(_ item: SidebarItem?) {
        guard let item else { return }
        // Choosing something else drops a duplicate search that was waiting for a scan.
        if let pending = pendingDuplicatesKey, item.sessionKey != pending {
            pendingDuplicatesKey = nil
        }
        switch item {
        case .compare(let id):
            detailMode = .compare(id)
        case .androidApps(let phoneKey):
            detailMode = .androidApps(phoneKey)
            loadPhoneApps(phoneKey)
        case .androidPhone(let phoneKey):
            detailMode = .androidPhone(phoneKey)
        case .volume(let path), .folder(let path):
            detailMode = .browse
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let key = Self.key(for: url)
            if let session = sessions[key] {
                if session.phase == .idle {
                    startScan(session)
                }
                // finished / scanning / cancelled / failed: just show what's there.
            } else {
                let session = ScanSession(url: url)
                sessions[key] = session
                observe(session)
                startScan(session)
            }
            openPendingDuplicatesIfReady(key)
        case .android(let key):
            detailMode = .browse
            if let session = sessions[key] {
                if session.phase == .idle {
                    startScan(session)
                }
            } else if let ref = android.ref(forSessionKey: key), let storage = android.storage(ref) {
                let session = ScanSession(phone: ref, storage: storage)
                sessions[key] = session
                observe(session)
                startScan(session)
            }
        case .iosDevice(let udid):
            detailMode = .iosOverview(udid)
            if let device = ios.device(udid), device.isConnected, device.usage == nil, device.state != .connecting {
                ios.connect(udid)
            }
        case .iosApps(let udid):
            detailMode = .iosApps(udid)
            ios.loadApps(udid)
        case .vault:
            detailMode = .vault
            vault.refresh()
        case .iosCamera(let key):
            detailMode = .browse
            if let session = sessions[key] {
                if session.phase == .idle {
                    startScan(session)
                }
            } else if let device = ios.device(forCameraSessionKey: key), device.isConnected {
                let session = ScanSession(iosDevice: device.udid)
                sessions[key] = session
                observe(session)
                startScan(session)
            }
        }
    }

    /// Nested ObservableObjects don't notify views that observe only AppModel, so forward their changes.
    private func observe(_ session: ScanSession) {
        sessionObservers[session.id] = session.objectWillChange
            .sink { [weak self] _ in
                // Defer so a session change that happens during a view update (for example a
                // Table writing its selection) doesn't publish AppModel in the same turn.
                let model = self
                // Main queue rather than a Swift concurrency task, so this still runs promptly
                // when the cooperative thread pool is busy, and still defers to the next
                // run-loop turn if the change happens during a view update.
                DispatchQueue.main.async {
                    model?.objectWillChange.send()
                }
            }
    }

    private func observe(_ comparison: CompareSession) {
        comparisonObservers[comparison.id] = comparison.objectWillChange
            .sink { [weak self] _ in
                let model = self
                // Main queue rather than a Swift concurrency task, so this still runs promptly
                // when the cooperative thread pool is busy, and still defers to the next
                // run-loop turn if the change happens during a view update.
                DispatchQueue.main.async {
                    model?.objectWillChange.send()
                }
            }
    }

    // MARK: Scanning

    /// Explicit rescan of the current sidebar item (Rescan button or ⌘R).
    func rescan() {
        guard detailMode == .browse, let session = currentSession, !session.isScanning else { return }
        startScan(session)
    }

    /// Cancels the scan of the current sidebar item only.
    func cancelScan() {
        currentSession?.task?.cancel()
    }

    private func startScan(_ session: ScanSession) {
        session.task?.cancel()
        session.generation += 1
        let generation = session.generation
        session.progress = ScanProgress()
        session.scanStartedAt = Date()
        session.phase = .scanning

        let sort = self.sort
        let mode = self.sizeMode
        let url = session.url
        let phone = session.phone
        let phoneTarget = phone.flatMap { android.scanTarget(for: $0) }
        let iosDevice = session.iosDeviceID
        let iosService = ios.service
        // Progress callbacks run on scanner worker threads. Hand the latest value to the main
        // queue directly (coalesced, so at most one update is queued) instead of going through
        // a Swift concurrency task, which can be starved while the scan keeps the CPU busy.
        let progressRelay = MainQueueRelay<ScanProgress> { [weak self] progress in
            self?.applyScanProgress(to: session, generation: generation, progress: progress)
        }
        session.task = Task { @MainActor [weak self] in
            let model = self
            defer {
                // Never leave the sidebar spinner running if this task ends without a finish call.
                if session.generation == generation, session.phase == .scanning {
                    model?.finishScanInterrupted(session, generation: generation, cancelled: false,
                                                 message: "The scan ended unexpectedly.")
                }
            }
            do {
                let scanResult: ScanResult
                if let phone {
                    guard let target = phoneTarget else { throw MTPError.notConnected }
                    scanResult = try await target.0.scan(storage: target.1, deviceKey: phone.phoneKey) { progress in
                        progressRelay.post(progress)
                    }.result
                    model?.android.refreshStorages(phone.phoneKey)
                } else if let iosDevice {
                    scanResult = try await IOSDeviceStore.scanCameraRoll(service: iosService, udid: iosDevice, rootURL: url) { progress in
                        progressRelay.post(progress)
                    }
                } else {
                    scanResult = try await DiskScanner().scan(root: url, options: IgnorePreferences.scanOptions()) { progress in
                        progressRelay.post(progress)
                    }
                }
                // Sorting millions of nodes takes a moment; do it off the main thread so the
                // window doesn't freeze at the end of a large scan.
                await Self.sortInBackground(scanResult.root, sort: sort, mode: mode)
                model?.finishScan(session, generation: generation, result: scanResult)
            } catch is CancellationError {
                // Keep showing the previous result if there is one.
                model?.finishScanInterrupted(session, generation: generation, cancelled: true, message: nil)
            } catch {
                let message = error.localizedDescription
                model?.finishScanInterrupted(session, generation: generation, cancelled: false, message: message)
            }
        }
    }

    /// Sorts a finished tree on a background GCD queue so large trees don't freeze the main thread.
    nonisolated private static func sortInBackground(_ root: FileNode, sort: FileNodeSort, mode: SizeMode) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                root.sortRecursively(sort, mode: mode)
                continuation.resume()
            }
        }
    }

    private func applyScanProgress(to session: ScanSession, generation: Int, progress: ScanProgress) {
        guard session.generation == generation, session.phase == .scanning else { return }
        session.progress = progress
    }

    /// Shows a finished scan whose tree has already been sorted (see `sortInBackground`).
    private func finishScan(_ session: ScanSession, generation: Int, result: ScanResult) {
        guard session.generation == generation else { return }
        session.result = result
        session.progress = result.progress
        session.scannedAt = Date()
        if session.focusID == nil || result.root.node(withID: session.focusID ?? "") == nil {
            session.focusID = result.root.id
        }
        session.selectedIDs = session.selectedIDs.filter { result.root.node(withID: $0) != nil }
        session.treeRevision += 1
        session.phase = .finished
        fullDiskAccessGranted = FullDiskAccess.isGranted()
        if let key = pendingDuplicatesKey, sessions[key] === session {
            openPendingDuplicatesIfReady(key)
        }
    }

    private func finishScanInterrupted(_ session: ScanSession, generation: Int, cancelled: Bool, message: String?) {
        guard session.generation == generation else { return }
        if session.result != nil {
            session.phase = .finished
        } else if cancelled {
            session.phase = .cancelled
        } else {
            session.phase = .failed(message ?? "Unknown error")
        }
        if let key = pendingDuplicatesKey, sessions[key] === session {
            if session.phase == .finished {
                // The rescan stopped, but the previous scan is still shown, so search that.
                openPendingDuplicatesIfReady(key)
            } else {
                pendingDuplicatesKey = nil
            }
        }
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder to scan"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addChosenFolder(url)
        let item = SidebarItem.folder(url.standardizedFileURL.path)
        if sidebarSelection == item {
            sidebarSelectionChanged(item)
        } else {
            sidebarSelection = item // the sidebar's onChange calls sidebarSelectionChanged
        }
    }

    private func addChosenFolder(_ url: URL) {
        let standardized = url.standardizedFileURL
        // Don't duplicate a drive already in the sidebar.
        if volumes.contains(where: { Self.key(for: $0.url) == standardized.path }) { return }
        if !chosenFolders.contains(where: { Self.key(for: $0) == standardized.path }) {
            chosenFolders.append(standardized)
            UserDefaults.standard.set(chosenFolders.map(\.path), forKey: chosenFoldersDefaultsKey)
        }
    }

    func removeChosenFolder(_ url: URL) {
        let key = Self.key(for: url)
        chosenFolders.removeAll { Self.key(for: $0) == key }
        UserDefaults.standard.set(chosenFolders.map(\.path), forKey: chosenFoldersDefaultsKey)
        sessions[key]?.task?.cancel()
        sessions[key] = nil
        if sidebarSelection == .folder(url.path) || sidebarSelection == .folder(key) {
            sidebarSelection = nil
        }
    }

    // MARK: Navigation and selection

    func setFocus(_ node: FileNode) {
        guard node.isDirectory, let session = currentSession else { return }
        session.focusID = node.id
    }

    func focusParent() {
        guard let session = currentSession, let focus = session.focus, let parent = focus.parent else { return }
        session.selectedIDs = [focus.id]
        session.focusID = parent.id
    }

    func select(_ node: FileNode?) {
        guard let session = currentSession else { return }
        session.selectedIDs = node.map { [$0.id] } ?? []
    }

    /// The selected item, or the treemap's focus folder when nothing is selected.
    var actionTarget: FileNode? { selectedNode ?? focus }

    private func resortAll() {
        let sort = self.sort
        let mode = self.sizeMode
        for session in sessions.values {
            guard let root = session.root else { continue }
            root.sortRecursively(sort, mode: mode)
            session.treeRevision += 1
        }
    }

    // MARK: File actions

    /// Phone items aren't on a mounted volume, so Finder can't show them.
    func canRevealInFinder(_ node: FileNode?) -> Bool {
        node?.url.isFileURL ?? false
    }

    func revealInFinder(_ node: FileNode) {
        guard node.url.isFileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    func revealInFinder(url: URL) {
        guard url.isFileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Removes an unplugged phone and its scans from the sidebar.
    func forgetPhone(_ phoneKey: String) {
        let prefix = "mtp:\(phoneKey):"
        for key in sessions.keys where key.hasPrefix(prefix) {
            sessions[key]?.task?.cancel()
            sessions[key] = nil
            sessionObservers[key] = nil
        }
        if let key = sidebarSelection?.sessionKey, key.hasPrefix(prefix) {
            sidebarSelection = nil
        }
        if sidebarSelection == .androidApps(phoneKey) || sidebarSelection == .androidPhone(phoneKey) {
            sidebarSelection = nil
            detailMode = .browse
        }
        android.forget(phoneKey)
    }

    /// Removes an unplugged iPhone/iPad and its Camera Roll scan from the sidebar.
    func forgetIOSDevice(_ udid: String) {
        let key = IOSDeviceEntry.cameraSessionKey(udid)
        sessions[key]?.task?.cancel()
        sessions[key] = nil
        sessionObservers[key] = nil
        let selected = sidebarSelection
        if selected == .iosDevice(udid) || selected == .iosApps(udid) || selected == .iosCamera(key) {
            sidebarSelection = nil
            detailMode = .browse
        }
        ios.forget(udid)
    }

    func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.url.path, forType: .string)
    }
}


/// What a comparison reports while it reads its sides and compares them.
private enum CompareUpdate: Sendable {
    case left(ScanProgress)
    case right(ScanProgress)
    case compare(CompareProgress)
}

extension AppModel {
    // MARK: Sides

    /// The endpoint a sidebar row stands for, if it can be compared.
    func endpoint(for item: SidebarItem) -> CompareEndpoint? {
        switch item {
        case .volume(let path), .folder(let path):
            return CompareEndpoint.folder(URL(fileURLWithPath: path, isDirectory: true))
        case .android(let key):
            guard let ref = android.ref(forSessionKey: key) else { return nil }
            return CompareEndpoint.phone(ref)
        case .compare, .androidApps, .androidPhone, .iosDevice, .iosApps, .iosCamera, .vault:
            return nil
        }
    }

    func displayName(for endpoint: CompareEndpoint) -> String {
        switch endpoint {
        case .folder(let url):
            let key = Self.key(for: url)
            if let volume = volumes.first(where: { Self.key(for: $0.url) == key }) { return volume.name }
            return key == "/" ? "Startup Disk" : url.lastPathComponent
        case .phone(let ref):
            let phoneName = android.phone(ref.phoneKey)?.name
            let storageName = android.storage(ref)?.displayName
            let parts = [phoneName, storageName].compactMap { $0 }
            return parts.isEmpty ? "Phone" : parts.joined(separator: " – ")
        }
    }

    func displayPath(for endpoint: CompareEndpoint) -> String {
        switch endpoint {
        case .folder(let url):
            return url.standardizedFileURL.path
        case .phone(let ref):
            let storageName = android.storage(ref)?.displayName ?? "storage"
            return "On the phone · \(storageName)"
        }
    }

    // MARK: Creating and editing comparisons

    /// Opens a new comparison. The left side starts as whatever is selected in the sidebar; both
    /// sides are chosen at the top of the comparison.
    func chooseFoldersToCompare() {
        let session = CompareSession()
        if let item = sidebarSelection, let endpoint = endpoint(for: item) {
            session.left = endpoint
            session.leftName = displayName(for: endpoint)
        }
        comparisons[session.id] = session
        comparisonOrder.append(session.id)
        observe(session)
        sidebarSelection = .compare(session.id)
        detailMode = .compare(session.id)
    }

    /// Puts a folder, drive or phone storage on one side. Starts comparing once both sides are set.
    func setEndpoint(_ endpoint: CompareEndpoint, side: PaneSide, in session: CompareSession) {
        guard !session.transferRunning else { return }
        session.task?.cancel()
        session.generation += 1
        let name = displayName(for: endpoint)
        if side == .left {
            session.left = endpoint
            session.leftName = name
            session.leftScannedAt = nil
            session.leftFromCache = false
        } else {
            session.right = endpoint
            session.rightName = name
            session.rightScannedAt = nil
            session.rightFromCache = false
        }
        session.result = nil
        session.selectedIDs = []
        session.anchorID = nil
        session.expanded = []
        session.phase = .idle
        session.notice = nil
        session.rebuildRows()
        applyDefaultCompareMode(session)
        if session.canCompare { runComparison(session) }
    }

    /// Asks for a folder with the standard open panel.
    func chooseFolder(for side: PaneSide, in session: CompareSession) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the \(side.title.uppercased()) folder to compare"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setEndpoint(CompareEndpoint.folder(url.standardizedFileURL), side: side, in: session)
    }

    var currentComparison: CompareSession? {
        if case .compare(let id) = detailMode { return comparisons[id] }
        return nil
    }

    // MARK: Comparing

    /// A private copy of a finished scan the comparison can read from any thread, if there is one
    /// worth using: a phone's scan whatever its age, a folder's if it's recent.
    private func cachedScan(for endpoint: CompareEndpoint) -> (root: FileNode, at: Date)? {
        let key: String
        let maxAge: TimeInterval
        switch endpoint {
        case .folder(let url):
            key = Self.key(for: url)
            maxAge = 600
        case .phone(let ref):
            key = ref.sessionKey
            maxAge = .infinity
        }
        guard let session = sessions[key], session.phase == .finished,
              let root = session.root, let at = session.scannedAt,
              Date().timeIntervalSince(at) < maxAge else { return nil }
        return (root.snapshot(), at)
    }

    /// Scans on the compared side's behalf when no recent scan exists.
    nonisolated private static func loadSide(endpoint: CompareEndpoint, cachedRoot: FileNode?,
                                             phoneConnection: MTPConnection?, phoneStorage: MTPStorageInfo?,
                                             update: @escaping @Sendable (ScanProgress) -> Void) async throws -> (root: FileNode, scan: ScanResult?) {
        if let cachedRoot { return (cachedRoot, nil) }
        switch endpoint {
        case .folder(let url):
            let result = try await DiskScanner().scan(root: url, options: IgnorePreferences.scanOptions()) { progress in
                update(progress)
            }
            return (result.root, result)
        case .phone(let ref):
            guard let phoneConnection, let phoneStorage else { throw MTPError.notConnected }
            let outcome = try await phoneConnection.scan(storage: phoneStorage, deviceKey: ref.phoneKey) { progress in
                update(progress)
            }
            return (outcome.result.root, outcome.result)
        }
    }

    /// Hands a scan made for a comparison to the sidebar's session for the same place, so browsing
    /// sees it too.
    private func publishScan(_ result: ScanResult, for endpoint: CompareEndpoint) {
        let key: String
        switch endpoint {
        case .folder(let url): key = Self.key(for: url)
        case .phone(let ref): key = ref.sessionKey
        }
        guard let session = sessions[key], session.phase != .scanning else { return }
        session.generation += 1
        finishScan(session, generation: session.generation, result: result)
    }

    /// Reads both sides (using recent scans where there are some) and compares them. `rescan` names
    /// sides that must be read again, for example after a transfer changed them.
    func runComparison(_ session: CompareSession, rescan: Set<PaneSide> = []) {
        guard let left = session.left, let right = session.right else { return }
        session.task?.cancel()
        session.generation += 1
        let generation = session.generation
        session.phase = .comparing
        session.stage = .scanning
        session.progress = CompareProgress()
        session.leftScan = nil
        session.rightScan = nil
        let options = session.options

        let leftCached = rescan.contains(.left) ? nil : cachedScan(for: left)
        let rightCached = rescan.contains(.right) ? nil : cachedScan(for: right)
        session.leftScannedAt = leftCached?.at
        session.rightScannedAt = rightCached?.at
        session.leftFromCache = leftCached != nil
        session.rightFromCache = rightCached != nil

        let leftPhone = left.phoneRef.flatMap { android.scanTarget(for: $0) }
        let rightPhone = right.phoneRef.flatMap { android.scanTarget(for: $0) }

        session.task = Task { @MainActor [weak self] in
            let model = self
            // Delivered straight to the main queue (one relay per kind of update, so a left-side
            // update never replaces a right-side one), not through a Swift concurrency task.
            let leftRelay = MainQueueRelay<ScanProgress> { [weak self] progress in
                self?.applyCompareUpdate(to: session, generation: generation, update: .left(progress))
            }
            let rightRelay = MainQueueRelay<ScanProgress> { [weak self] progress in
                self?.applyCompareUpdate(to: session, generation: generation, update: .right(progress))
            }
            let compareRelay = MainQueueRelay<CompareProgress> { [weak self] progress in
                self?.applyCompareUpdate(to: session, generation: generation, update: .compare(progress))
            }
            do {
                async let leftLoad = Self.loadSide(endpoint: left, cachedRoot: leftCached?.root,
                                                   phoneConnection: leftPhone?.0, phoneStorage: leftPhone?.1) { progress in
                    leftRelay.post(progress)
                }
                async let rightLoad = Self.loadSide(endpoint: right, cachedRoot: rightCached?.root,
                                                    phoneConnection: rightPhone?.0, phoneStorage: rightPhone?.1) { progress in
                    rightRelay.post(progress)
                }
                let leftLoaded = try await leftLoad
                let rightLoaded = try await rightLoad

                // A comparison reads its own copy: publishing a scan to the sidebar sorts it in place.
                let leftTree = leftLoaded.scan != nil ? leftLoaded.root.snapshot() : leftLoaded.root
                let rightTree = rightLoaded.scan != nil ? rightLoaded.root.snapshot() : rightLoaded.root
                let now = Date()
                if let scan = leftLoaded.scan {
                    if let model { await Self.sortInBackground(scan.root, sort: model.sort, mode: model.sizeMode) }
                    model?.publishScan(scan, for: left)
                }
                if let scan = rightLoaded.scan {
                    if let model { await Self.sortInBackground(scan.root, sort: model.sort, mode: model.sizeMode) }
                    model?.publishScan(scan, for: right)
                }
                model?.beginComparingStage(session, generation: generation,
                                           leftAt: leftLoaded.scan != nil ? now : leftCached?.at,
                                           rightAt: rightLoaded.scan != nil ? now : rightCached?.at)

                let result = try await FolderComparer().compare(leftTree: leftTree, rightTree: rightTree, options: options) { progress in
                    compareRelay.post(progress)
                }
                model?.finishComparison(session, generation: generation, result: result,
                                        leftTree: leftTree, rightTree: rightTree)
            } catch is CancellationError {
                model?.finishComparisonInterrupted(session, generation: generation, cancelled: true, message: nil)
            } catch {
                let message = error.localizedDescription
                model?.finishComparisonInterrupted(session, generation: generation, cancelled: false, message: message)
            }
        }
    }

    private func applyCompareUpdate(to session: CompareSession, generation: Int, update: CompareUpdate) {
        guard session.generation == generation, session.phase == .comparing else { return }
        switch update {
        case .left(let progress): session.leftScan = progress
        case .right(let progress): session.rightScan = progress
        case .compare(let progress): session.progress = progress
        }
    }

    private func beginComparingStage(_ session: CompareSession, generation: Int, leftAt: Date?, rightAt: Date?) {
        guard session.generation == generation else { return }
        session.stage = .comparing
        session.leftScan = nil
        session.rightScan = nil
        session.leftScannedAt = leftAt
        session.rightScannedAt = rightAt
    }

    private func finishComparison(_ session: CompareSession, generation: Int, result: CompareResult,
                                  leftTree: FileNode? = nil, rightTree: FileNode? = nil) {
        guard session.generation == generation else { return }
        session.result = result
        session.leftTree = leftTree
        session.rightTree = rightTree
        session.phase = .finished
        session.selectedIDs = session.selectedIDs.filter { session.node(withID: $0) != nil }
        if session.expanded.isEmpty { session.expandTopLevelDifferences() }
        session.rebuildRows()
    }

    /// Size-only is the useful default when a phone is involved: copies of phone files often get
    /// a new modified date, which would otherwise make almost every file look different.
    private func applyDefaultCompareMode(_ session: CompareSession) {
        guard !session.userPickedMode else { return }
        let phone = session.left?.isPhone == true || session.right?.isPhone == true
        session.options.mode = phone ? .size : .sizeAndDate
    }

    private func finishComparisonInterrupted(_ session: CompareSession, generation: Int, cancelled: Bool, message: String?) {
        guard session.generation == generation else { return }
        if session.result != nil {
            session.phase = .finished
            if let message { session.notice = "Couldn't refresh the comparison: \(message)" }
        } else if cancelled {
            session.phase = .cancelled
        } else {
            session.phase = .failed(message ?? "Unknown error")
        }
    }

    func cancelComparison(_ session: CompareSession) {
        session.task?.cancel()
    }

    func removeComparison(_ id: UUID) {
        comparisons[id]?.task?.cancel()
        comparisons[id]?.transferCancel?.set()
        comparisons[id]?.transferTask?.cancel()
        comparisons[id] = nil
        comparisonOrder.removeAll { $0 == id }
        comparisonObservers[id] = nil
        if sidebarSelection == .compare(id) {
            sidebarSelection = nil
            detailMode = .browse
        }
    }

    func swapComparisonSides(_ session: CompareSession) {
        guard !session.transferRunning else { return }
        swap(&session.left, &session.right)
        swap(&session.leftName, &session.rightName)
        swap(&session.leftScannedAt, &session.rightScannedAt)
        swap(&session.leftFromCache, &session.rightFromCache)
        if session.sort.side == .left {
            var next = session.sort
            next.side = .right
            session.applySort(next)
        } else if session.sort.side == .right {
            var next = session.sort
            next.side = .left
            session.applySort(next)
        }
        session.selectedIDs = []
        session.anchorID = nil
        session.expanded = []
        if session.canCompare {
            runComparison(session)
        } else {
            session.result = nil
            session.phase = .idle
            session.rebuildRows()
        }
    }

    // MARK: Copy and move

    /// Why a transfer can't start, or nil.
    private func transferProblem(_ session: CompareSession, from source: CompareEndpoint, to target: CompareEndpoint) -> String? {
        if let a = source.phoneRef, let b = target.phoneRef, a.phoneKey != b.phoneKey {
            return "Copying from one phone straight to another isn't supported. Copy to the Mac first."
        }
        for endpoint in [source, target] {
            if let ref = endpoint.phoneRef, android.scanTarget(for: ref) == nil {
                return "The phone isn't connected. Unlock it, choose File Transfer, and click Connect."
            }
        }
        return nil
    }

    /// Works out what copying or moving the selected rows would do and asks the user to confirm.
    func beginTransfer(_ session: CompareSession, direction: TransferDirection, kind: TransferKind) {
        guard session.phase == .finished, !session.transferRunning, session.pending == nil else { return }
        guard let left = session.left, let right = session.right else { return }
        let nodes = session.selectedNodes
        guard !nodes.isEmpty else {
            session.notice = "Select one or more items first."
            return
        }
        let source = direction == .leftToRight ? left : right
        let target = direction == .leftToRight ? right : left
        if let problem = transferProblem(session, from: source, to: target) {
            session.notice = problem
            return
        }
        let plan = TransferPlanner.plan(nodes: nodes, direction: direction, kind: kind)
        if plan.items.isEmpty && plan.blocked.isEmpty {
            session.notice = plan.identicalCount > 0 ? "Those items are already identical on both sides."
                                                    : "Nothing to \(kind == .copy ? "copy" : "move") from that side."
            return
        }
        session.notice = nil
        session.pending = PendingTransfer(plan: plan, resolutions: [:],
                                          sourceName: direction == .leftToRight ? session.leftName : session.rightName,
                                          targetName: direction == .leftToRight ? session.rightName : session.leftName,
                                          sourceIsPhone: source.isPhone, targetIsPhone: target.isPhone)
    }

    func cancelPendingTransfer(_ session: CompareSession) {
        session.pending = nil
    }

    /// The user confirmed the sheet: run it.
    func confirmTransfer(_ session: CompareSession) {
        guard let pending = session.pending, !session.transferRunning,
              let left = session.left, let right = session.right else { return }
        session.pending = nil
        let plan = pending.plan
        let resolutions = pending.resolutions
        let source = plan.direction == .leftToRight ? left : right
        let target = plan.direction == .leftToRight ? right : left
        let sourceSide: PaneSide = plan.direction == .leftToRight ? .left : .right

        var connection: MTPConnection?
        var storageIDs: [UInt32] = []
        for endpoint in [source, target] {
            if let ref = endpoint.phoneRef {
                guard let phone = android.scanTarget(for: ref) else {
                    session.notice = "The phone isn't connected."
                    return
                }
                connection = phone.0
                storageIDs.append(ref.storageID)
            }
        }

        let cancel = TransferCancel()
        session.transferCancel = cancel
        session.transferRunning = true
        session.transferKind = plan.kind
        session.transferProgress = TransferProgress()
        session.notice = nil

        let phoneConnection = connection
        let phoneStorageIDs = storageIDs
        session.transferTask = Task { @MainActor [weak self] in
            let model = self
            let (stream, continuation) = AsyncStream<TransferProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let consumeProgress = Task { @MainActor in
                for await progress in stream {
                    session.transferProgress = progress
                    // Coalesce: at most about ten updates a second.
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            var report = TransferReport()
            do {
                report = try await Self.executeTransfer(plan: plan, resolutions: resolutions, source: source, target: target,
                                                        phoneConnection: phoneConnection, phoneStorageIDs: phoneStorageIDs,
                                                        cancel: cancel) { progress in
                    continuation.yield(progress)
                }
            } catch is CancellationError {
                report.cancelled = true
            } catch {
                report.failures.append(TransferFailure(relativePath: "", message: error.localizedDescription))
            }
            continuation.finish()
            await consumeProgress.value
            model?.finishTransfer(session, plan: plan, report: report, sourceSide: sourceSide)
        }
    }

    func cancelTransfer(_ session: CompareSession) {
        session.transferCancel?.set()
        session.transferTask?.cancel()
    }

    /// Runs the engine off the main thread: on the phone connection's queue when a phone is involved.
    nonisolated private static func executeTransfer(plan: TransferPlan, resolutions: [String: ConflictResolution],
                                                    source: CompareEndpoint, target: CompareEndpoint,
                                                    phoneConnection: MTPConnection?, phoneStorageIDs: [UInt32],
                                                    cancel: TransferCancel,
                                                    progress: @escaping @Sendable (TransferProgress) -> Void) async throws -> TransferReport {
        let kind = plan.kind
        func run(_ phones: [UInt32: PhoneTransferEndpoint], _ phoneCancelled: () -> Bool) -> TransferReport {
            func endpoint(_ side: CompareEndpoint) -> TransferEndpoint? {
                switch side {
                case .folder(let url): return LocalTransferEndpoint(root: url)
                case .phone(let ref): return phones[ref.storageID]
                }
            }
            guard let from = endpoint(source), let to = endpoint(target) else {
                var report = TransferReport()
                report.failures.append(TransferFailure(relativePath: "", message: "The phone isn't connected."))
                return report
            }
            let engine = TransferEngine(kind: kind, source: from, target: to)
            return engine.run(plan: plan, resolutions: resolutions, progress: progress) {
                cancel.isSet || phoneCancelled()
            }
        }
        if let phoneConnection {
            return try await phoneConnection.withPhoneEndpoints(storageIDs: phoneStorageIDs) { phones, isCancelled in
                run(phones, isCancelled)
            }
        }
        return await Task.detached(priority: .userInitiated) {
            run([:], { false })
        }.value
    }

    private func finishTransfer(_ session: CompareSession, plan: TransferPlan, report: TransferReport, sourceSide: PaneSide) {
        session.transferRunning = false
        session.transferProgress = nil
        session.transferTask = nil
        session.transferCancel = nil

        var parts: [String] = []
        let past = plan.kind == .copy ? "Copied" : "Moved"
        if report.filesCopied > 0 {
            parts.append("\(past) \(report.filesCopied.formatted()) \(report.filesCopied == 1 ? "file" : "files") (\(SizeFormatter.string(report.bytesCopied)))")
        } else if plan.kind == .move, report.sourceRemoved > 0 {
            parts.append("Removed \(report.sourceRemoved.formatted()) \(report.sourceRemoved == 1 ? "item" : "items") already on the other side")
        }
        if !report.skipped.isEmpty { parts.append("\(report.skipped.count.formatted()) skipped") }
        if !report.failures.isEmpty { parts.append("\(report.failures.count.formatted()) failed") }
        if report.cancelled { parts.append("cancelled") }
        session.notice = parts.isEmpty ? "Nothing was changed." : parts.joined(separator: " · ")

        if !report.failures.isEmpty || report.cancelled {
            session.outcome = TransferOutcome(kind: plan.kind, direction: plan.direction, report: report)
        }
        guard report.created + report.filesCopied + report.sourceRemoved > 0 else { return }
        Task { @MainActor [weak self] in
            await self?.patchAfterTransfer(session, plan: plan, report: report, sourceSide: sourceSide)
        }
    }

    // MARK: Patch trees after a transfer or delete (no full phone rescan)

    /// Re-lists only the folders a transfer touched, then compares the two trees in memory.
    private func patchAfterTransfer(_ session: CompareSession, plan: TransferPlan, report: TransferReport, sourceSide: PaneSide) async {
        let targetSide = sourceSide.other
        if let target = session.endpoint(targetSide) {
            await refreshTrees(for: target, in: session, written: report.writtenPaths, removed: [])
        }
        if plan.kind == .move, let source = session.endpoint(sourceSide) {
            await refreshTrees(for: source, in: session, written: [], removed: report.removedSourcePaths)
        }
        await recompareInMemory(session)
    }

    /// Scan-session and compare-session trees that represent this endpoint.
    private func trees(for endpoint: CompareEndpoint, in comparison: CompareSession?) -> [FileNode] {
        var result: [FileNode] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ node: FileNode?) {
            guard let node, seen.insert(ObjectIdentifier(node)).inserted else { return }
            result.append(node)
        }
        if let comparison {
            if comparison.left == endpoint { add(comparison.leftTree) }
            if comparison.right == endpoint { add(comparison.rightTree) }
        }
        let key: String
        switch endpoint {
        case .folder(let url): key = Self.key(for: url)
        case .phone(let ref): key = ref.sessionKey
        }
        add(sessions[key]?.root)
        return result
    }

    private func refreshTrees(for endpoint: CompareEndpoint, in comparison: CompareSession?,
                              written: [String], removed: [String]) async {
        let trees = trees(for: endpoint, in: comparison)
        for path in removed {
            for tree in trees { _ = tree.detach(relativePath: path) }
        }
        switch endpoint {
        case .folder(let url):
            let sort = self.sort, mode = self.sizeMode
            for path in written {
                let dest = path.split(separator: "/").reduce(url) { $0.appendingPathComponent(String($1)) }
                guard let node = try? FileNode.readLocal(url: dest) else { continue }
                if node.kind == .directory, trees.contains(where: { $0.node(atRelativePath: path) != nil }) {
                    continue // keep existing folder contents; the files in it are placed separately
                }
                for tree in trees { tree.place(node, atRelativePath: path, sort: sort, mode: mode) }
            }
        case .phone(let ref):
            var folders = Set<String>()
            for path in written {
                var parent = RelativePath.split(path).parent
                while true {
                    folders.insert(parent)
                    if parent.isEmpty { break }
                    parent = RelativePath.split(parent).parent
                }
            }
            for path in written {
                // A created folder should be listed too, once its parent has been refreshed.
                folders.insert(path)
            }
            let ordered = folders.sorted { $0.split(separator: "/").count < $1.split(separator: "/").count }
            await refreshPhoneFolders(ordered, ref: ref, trees: trees)
        }
        let key: String
        switch endpoint {
        case .folder(let url): key = Self.key(for: url)
        case .phone(let ref): key = ref.sessionKey
        }
        if let session = sessions[key] {
            session.treeRevision += 1
        }
    }

    private func refreshPhoneFolders(_ folders: [String], ref: PhoneStorageRef, trees: [FileNode]) async {
        guard let target = android.scanTarget(for: ref) else { return }
        let (connection, storage) = target
        for relative in folders {
            for tree in trees {
                guard let node = tree.node(atRelativePath: relative), node.kind == .directory else { continue }
                let handle = relative.isEmpty ? MTPHandle.root : UInt32(truncatingIfNeeded: node.objectID)
                _ = try? await connection.refreshFolder(node, handle: handle, storage: storage)
            }
        }
    }

    /// Compares the already-patched trees; a phone is not scanned again.
    func recompareInMemory(_ session: CompareSession) async {
        guard let left = session.leftTree, let right = session.rightTree else {
            runComparison(session)
            return
        }
        session.task?.cancel()
        session.generation += 1
        let generation = session.generation
        session.phase = .comparing
        session.stage = .comparing
        let options = session.options
        let leftSnap = left.snapshot()
        let rightSnap = right.snapshot()
        session.task = Task { @MainActor [weak self] in
            let model = self
            do {
                let result = try await FolderComparer().compare(leftTree: leftSnap, rightTree: rightSnap, options: options)
                model?.finishComparison(session, generation: generation, result: result, leftTree: left, rightTree: right)
            } catch is CancellationError {
                model?.finishComparisonInterrupted(session, generation: generation, cancelled: true, message: nil)
            } catch {
                model?.finishComparisonInterrupted(session, generation: generation, cancelled: false, message: error.localizedDescription)
            }
        }
    }

    // MARK: Delete / Move to Trash

    /// Browse mode: the selected items in the current outline or treemap (multi-select).
    func beginBrowseDeletion() {
        guard detailMode == .browse, !browseDeletionRunning, pendingBrowseDeletion == nil, let session = currentSession, session.phase == .finished else { return }
        // iPhone access is read-only.
        guard session.iosDeviceID == nil else { return }
        guard let root = session.root else { return }
        let ids = session.selectedIDs
        let nodes = ids.compactMap { root.node(withID: $0) }
        guard !nodes.isEmpty else { return }
        var plan = DeletionPlanner.plan(nodes: nodes, isPhone: session.phone != nil)
        plan.items.removeAll { $0.entry.relativePath.isEmpty }
        guard !plan.isEmpty else { return }
        deletionMode = .vault
        pendingBrowseDeletion = plan
    }

    func cancelBrowseDeletion() { pendingBrowseDeletion = nil }

    func confirmBrowseDeletion() {
        guard let plan = pendingBrowseDeletion, let session = currentSession else { return }
        pendingBrowseDeletion = nil
        let phone = session.phone
        let rootURL = session.url
        let cancel = TransferCancel()
        let mode = deletionMode
        let batch = UUID()
        let vault = self.vault.vault
        browseDeletionRunning = true

        Task { @MainActor [weak self] in
            let model = self
            var report = DeletionReport()
            do {
                report = try await Self.executeDeletion(plan: plan, folder: phone == nil ? rootURL : nil,
                                                        phoneRef: phone, phoneConnection: phone.flatMap { model?.android.scanTarget(for: $0)?.0 },
                                                        mode: mode, vault: vault, batch: batch,
                                                        cancel: cancel)
            } catch is CancellationError {
                report.cancelled = true
            } catch {
                report.failures.append(TransferFailure(relativePath: "", message: error.localizedDescription))
            }
            model?.finishBrowseDeletion(session, plan: plan, report: report)
            model?.offerUndo(report: report, plan: plan, mode: phone == nil ? mode : nil, batch: batch)
            if phone == nil, let store = model?.duplicateStores[Self.key(for: rootURL)] {
                let base = rootURL.standardizedFileURL.path
                store.removeDeleted(Set(report.removedPaths.map { base == "/" ? "/" + $0 : base + "/" + $0 }))
            }
        }
    }

    /// Compare mode: delete the selected rows from one pane.
    func beginDeletion(_ session: CompareSession, fromLeft: Bool) {
        guard session.phase == .finished, !session.transferRunning, !session.deletionRunning, session.pendingDeletion == nil else { return }
        let nodes = session.selectedNodes
        guard !nodes.isEmpty else {
            session.notice = "Select one or more items first."
            return
        }
        let endpoint = fromLeft ? session.left : session.right
        var plan = DeletionPlanner.plan(nodes: nodes, takeLeft: fromLeft, isPhone: endpoint?.isPhone == true)
        plan.items.removeAll { $0.entry.relativePath.isEmpty }
        if plan.isEmpty {
            session.notice = "Nothing to delete on the \(fromLeft ? "left" : "right") side."
            return
        }
        session.notice = nil
        session.deletionFromLeft = fromLeft
        deletionMode = .vault
        session.pendingDeletion = plan
    }

    func cancelPendingDeletion(_ session: CompareSession) { session.pendingDeletion = nil }

    func confirmDeletion(_ session: CompareSession) {
        guard let plan = session.pendingDeletion, !session.deletionRunning else { return }
        session.pendingDeletion = nil
        let fromLeft = session.deletionFromLeft
        guard let endpoint = fromLeft ? session.left : session.right else { return }
        if let ref = endpoint.phoneRef, android.scanTarget(for: ref) == nil {
            session.notice = "The phone isn't connected."
            return
        }
        let cancel = TransferCancel()
        session.transferCancel = cancel
        session.deletionRunning = true

        let folder = endpoint.folderURL
        let phone = endpoint.phoneRef
        let connection = phone.flatMap { android.scanTarget(for: $0)?.0 }
        let mode = deletionMode
        let batch = UUID()
        let vault = self.vault.vault

        Task { @MainActor [weak self] in
            let model = self
            var report = DeletionReport()
            do {
                report = try await Self.executeDeletion(plan: plan, folder: folder, phoneRef: phone,
                                                        phoneConnection: connection,
                                                        mode: mode, vault: vault, batch: batch,
                                                        cancel: cancel)
            } catch is CancellationError {
                report.cancelled = true
            } catch {
                report.failures.append(TransferFailure(relativePath: "", message: error.localizedDescription))
            }
            model?.finishCompareDeletion(session, plan: plan, report: report, fromLeft: fromLeft)
            model?.offerUndo(report: report, plan: plan, mode: phone == nil ? mode : nil, batch: batch)
        }
    }

    nonisolated private static func executeDeletion(plan: DeletionPlan, folder: URL?, phoneRef: PhoneStorageRef?,
                                                    phoneConnection: MTPConnection?,
                                                    mode: DeletionMode, vault: Vault, batch: UUID,
                                                    cancel: TransferCancel) async throws -> DeletionReport {
        if let phoneConnection, let phoneRef {
            return try await phoneConnection.withPhoneEndpoints(storageIDs: [phoneRef.storageID]) { phones, isCancelled in
                guard let endpoint = phones[phoneRef.storageID] else {
                    var report = DeletionReport()
                    report.failures.append(TransferFailure(relativePath: "", message: "The phone isn't connected."))
                    return report
                }
                return DeletionEngine(endpoint: endpoint).run(plan: plan, isCancelled: { cancel.isSet || isCancelled() })
            }
        }
        guard let folder else {
            var report = DeletionReport()
            report.failures.append(TransferFailure(relativePath: "", message: "There's nowhere to delete from."))
            return report
        }
        var sizes: [String: Int64] = [:]
        for item in plan.items {
            sizes[item.entry.side.url.standardizedFileURL.path] = item.size
        }
        let remover = LocalRemoval.remover(mode: mode, vault: vault, batch: batch, sizes: sizes)
        return await Task.detached(priority: .userInitiated) {
            DeletionEngine(endpoint: LocalTransferEndpoint(root: folder, trash: remover)).run(plan: plan, isCancelled: { cancel.isSet })
        }.value
    }

    private func finishBrowseDeletion(_ session: ScanSession, plan: DeletionPlan, report: DeletionReport) {
        browseDeletionRunning = false
        applyDeletionReport(report, to: session.root)
        session.selectedIDs = session.selectedIDs.filter { session.root?.node(withID: $0) != nil }
        session.treeRevision += 1
        for comparison in comparisons.values {
            var touched = false
            if let left = comparison.left, trees(for: left, in: comparison).contains(where: { $0 === session.root }) {
                for path in report.removedPaths { _ = comparison.leftTree?.detach(relativePath: path) }
                touched = true
            }
            if let right = comparison.right, trees(for: right, in: comparison).contains(where: { $0 === session.root }) {
                for path in report.removedPaths { _ = comparison.rightTree?.detach(relativePath: path) }
                touched = true
            }
            if touched {
                Task { @MainActor [weak self] in
                    await self?.recompareInMemory(comparison)
                }
            }
        }
        announceDeletion(report, plan: plan)
    }

    private func finishCompareDeletion(_ session: CompareSession, plan: DeletionPlan, report: DeletionReport, fromLeft: Bool) {
        session.deletionRunning = false
        session.transferCancel = nil
        let endpoint = fromLeft ? session.left : session.right
        if let endpoint {
            for tree in trees(for: endpoint, in: session) {
                applyDeletionReport(report, to: tree)
            }
            if let key: String = {
                switch endpoint {
                case .folder(let url): return Self.key(for: url)
                case .phone(let ref): return ref.sessionKey
                }
            }() {
                sessions[key]?.treeRevision += 1
            }
        }
        if let root = session.result?.root {
            for path in report.removedPaths { root.drop(relativePath: path, left: fromLeft) }
        }
        session.selectedIDs = session.selectedIDs.filter { session.node(withID: $0) != nil }
        session.rebuildRows()
        announceDeletion(report, plan: plan, on: session)
        // Rebuild statuses and folder totals by comparing the patched trees in memory.
        if !report.removedPaths.isEmpty {
            Task { @MainActor [weak self] in
                await self?.recompareInMemory(session)
            }
        }
    }

    private func applyDeletionReport(_ report: DeletionReport, to root: FileNode?) {
        guard let root else { return }
        for path in report.removedPaths { _ = root.detach(relativePath: path) }
    }

    private func announceDeletion(_ report: DeletionReport, plan: DeletionPlan, on session: CompareSession? = nil) {
        var parts: [String] = []
        if report.removed > 0 {
            let verb: String
            if plan.phoneCount > 0 && plan.macCount == 0 {
                verb = "Deleted"
            } else {
                switch deletionMode {
                case .vault: verb = "Moved to the Vault"
                case .trash: verb = "Moved to Trash"
                case .permanent: verb = "Deleted"
                }
            }
            parts.append("\(verb) \(report.removed.formatted()) \(report.removed == 1 ? "item" : "items")")
        }
        if !report.failures.isEmpty { parts.append("\(report.failures.count.formatted()) failed") }
        if report.cancelled { parts.append("cancelled") }
        var text = parts.isEmpty ? "Nothing was deleted." : parts.joined(separator: " · ")
        if !report.failures.isEmpty {
            text += " · " + report.failures.map(\.message).prefix(3).joined(separator: " ")
        }
        if let session { session.notice = text }
    }

    // MARK: Vault and Undo

    private func offerUndo(report: DeletionReport, plan: DeletionPlan, mode: DeletionMode?, batch: UUID) {
        guard mode == .vault, report.removed > 0 else {
            if mode != nil { vault.refresh() }
            return
        }
        let first = plan.items.first { report.removedPaths.contains($0.entry.relativePath) }?.entry.name ?? ""
        let banner = UndoDeletion(batchID: batch, count: report.removed, bytes: report.bytes, firstName: first)
        undoDeletion = banner
        vault.refresh()
        // Leave it up long enough to notice; the Vault screen still has everything afterwards.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if self?.undoDeletion?.id == banner.id { self?.undoDeletion = nil }
        }
    }

    func dismissUndo() { undoDeletion = nil }

    /// Puts back everything from the last delete into the vault.
    func undoLastDeletion() {
        guard let banner = undoDeletion else { return }
        undoDeletion = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            let urls = await self.vault.restore(batch: banner.batchID)
            await self.placeRestored(urls)
        }
    }

    /// Restores items from the Vault screen and puts them back into any open scans.
    func restoreFromVault(_ items: [VaultItem], keepBoth: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let urls = await self.vault.restore(items, keepBoth: keepBoth)
            await self.placeRestored(urls)
        }
    }

    /// Adds restored files and folders back into scans and comparisons that cover them.
    private func placeRestored(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let sort = self.sort, mode = self.sizeMode
        var touchedComparisons: [CompareSession] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            let node: FileNode?
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                node = try? await DiskScanner().scan(root: url).root
            } else {
                node = try? FileNode.readLocal(url: url)
            }
            guard let node else { continue }
            var placedTrees = Set<ObjectIdentifier>()
            func place(in tree: FileNode?, rootPath: String) {
                guard let tree, path != rootPath, Self.pathIsInside(path, root: rootPath),
                      placedTrees.insert(ObjectIdentifier(tree)).inserted else { return }
                let relative = rootPath == "/" ? String(path.dropFirst()) : String(path.dropFirst(rootPath.count + 1))
                _ = tree.detach(relativePath: relative) // never list it twice
                tree.place(node.snapshot(), atRelativePath: relative, sort: sort, mode: mode)
            }
            for session in sessions.values where session.phone == nil && session.iosDeviceID == nil {
                let rootPath = session.url.standardizedFileURL.path
                let before = placedTrees.count
                place(in: session.root, rootPath: rootPath)
                if placedTrees.count != before { session.treeRevision += 1 }
            }
            for comparison in comparisons.values {
                var touched = false
                if case .folder(let left)? = comparison.left {
                    let rootPath = left.standardizedFileURL.path
                    if Self.pathIsInside(path, root: rootPath) { place(in: comparison.leftTree, rootPath: rootPath); touched = true }
                }
                if case .folder(let right)? = comparison.right {
                    let rootPath = right.standardizedFileURL.path
                    if Self.pathIsInside(path, root: rootPath) { place(in: comparison.rightTree, rootPath: rootPath); touched = true }
                }
                if touched, !touchedComparisons.contains(where: { $0 === comparison }) { touchedComparisons.append(comparison) }
            }
        }
        for comparison in touchedComparisons {
            await recompareInMemory(comparison)
        }
    }


    // MARK: Folder actions (right-click)

    /// True for a folder on the Mac. Phone and iPhone folders keep their current menu.
    func isMacFolder(_ node: FileNode) -> Bool {
        node.isDirectory && node.url.isFileURL
    }

    /// Compare This Folder…: starts a comparison with this Mac folder on the left.
    /// The other side is chosen at the top of the comparison, as with Compare Folders….
    func compareFolder(_ url: URL) {
        guard url.isFileURL else { return }
        let session = CompareSession()
        let endpoint = CompareEndpoint.folder(url.standardizedFileURL)
        session.left = endpoint
        session.leftName = displayName(for: endpoint)
        comparisons[session.id] = session
        comparisonOrder.append(session.id)
        observe(session)
        sidebarSelection = .compare(session.id)
        detailMode = .compare(session.id)
    }

    /// Scan This Folder: scans this folder on its own and lists it under Folders,
    /// the same way Scan Folder… does for a folder picked in the open panel.
    func scanFolder(_ url: URL) {
        guard url.isFileURL else { return }
        addChosenFolder(url)
        selectSidebarItem(sidebarItem(forMacFolder: url))
    }

    /// Find Duplicates in This Folder, for a folder in the outline or the treemap.
    /// Searches the folder that was clicked, inside the scan that is already open.
    func findDuplicates(in node: FileNode) {
        guard isMacFolder(node), let session = currentSession,
              session.phone == nil, session.iosDeviceID == nil,
              session.phase == .finished, let root = session.root else { return }
        let folder = root.id == node.id ? root : (root.node(withID: node.id) ?? root.node(withID: node.url.standardizedFileURL.path))
        guard let folder, folder.isDirectory else { return }
        showDuplicates(of: folder, in: session, key: Self.key(for: session.url))
    }

    /// Find Duplicates in This Folder, for a folder or drive in the sidebar.
    /// Selects it, scans it first if it hasn't been scanned, then searches the whole folder.
    func findDuplicates(inSidebarFolder url: URL) {
        guard url.isFileURL else { return }
        let key = Self.key(for: url)
        pendingDuplicatesKey = key
        let item = sidebarItem(forMacFolder: url)
        if sidebarSelection == item {
            sidebarSelectionChanged(item)
        } else {
            selectSidebarItem(item)
        }
    }

    /// The sidebar row for a Mac folder: its drive row when the folder is a mounted drive.
    private func sidebarItem(forMacFolder url: URL) -> SidebarItem {
        let key = Self.key(for: url)
        if let volume = volumes.first(where: { Self.key(for: $0.url) == key }) {
            return .volume(volume.url.path)
        }
        return .folder(url.standardizedFileURL.path)
    }

    private func selectSidebarItem(_ item: SidebarItem) {
        if sidebarSelection == item {
            sidebarSelectionChanged(item)
        } else {
            sidebarSelection = item // the sidebar's onChange calls sidebarSelectionChanged
        }
    }

    /// Opens the waiting duplicate search once the sidebar folder's scan has finished.
    private func openPendingDuplicatesIfReady(_ key: String) {
        guard pendingDuplicatesKey == key, let session = sessions[key],
              session.phone == nil, session.iosDeviceID == nil else { return }
        if session.phase == .idle {
            startScan(session)
            return
        }
        guard session.phase == .finished, let root = session.root else {
            if session.phase != .scanning { pendingDuplicatesKey = nil }
            return
        }
        pendingDuplicatesKey = nil
        showDuplicates(of: root, in: session, key: key)
    }

    private func showDuplicates(of folder: FileNode, in session: ScanSession, key: String) {
        guard let root = session.root else { return }
        let store: DuplicatesStore
        if let existing = duplicateStores[key] {
            store = existing
        } else {
            store = DuplicatesStore(sessionKey: key, rootName: session.url.path)
            duplicateStores[key] = store
            duplicateObservers[key] = store.objectWillChange.sink { [weak self] _ in
                let model = self
                Task { @MainActor in model?.objectWillChange.send() }
            }
        }
        detailMode = .duplicates(key)
        store.updateContext(root: root, focus: session.focus)
        store.searchFolder(folder)
    }

    // MARK: Duplicates

    /// The duplicate search for the current scan, if one was started.
    var currentDuplicates: DuplicatesStore? {
        if case .duplicates(let key) = detailMode { return duplicateStores[key] }
        return nil
    }

    func duplicates(forSessionKey key: String) -> DuplicatesStore? { duplicateStores[key] }

    var canFindDuplicates: Bool {
        guard let session = currentSession else { return false }
        return session.phase == .finished && session.phone == nil && session.iosDeviceID == nil && session.root != nil
    }

    /// Opens Duplicates for the current scan, starting a search the first time.
    func showDuplicates() {
        guard canFindDuplicates, let session = currentSession, let root = session.root,
              let key = sidebarSelection?.sessionKey else { return }
        let store: DuplicatesStore
        if let existing = duplicateStores[key] {
            store = existing
        } else {
            store = DuplicatesStore(sessionKey: key, rootName: session.url.path)
            duplicateStores[key] = store
            duplicateObservers[key] = store.objectWillChange.sink { [weak self] _ in
                let model = self
                Task { @MainActor in model?.objectWillChange.send() }
            }
        }
        detailMode = .duplicates(key)
        store.updateContext(root: root, focus: session.focus)
        if !store.hasResults && !store.isRunning {
            store.start()
        }
    }

    /// Starts a duplicate search for the current scan without opening the Duplicates screen,
    /// for the Duplicates filter.
    func findDuplicatesInBackground() {
        guard canFindDuplicates, let session = currentSession, let root = session.root else { return }
        let key = Self.key(for: session.url)
        let store: DuplicatesStore
        if let existing = duplicateStores[key] {
            store = existing
        } else {
            store = DuplicatesStore(sessionKey: key, rootName: session.url.path)
            duplicateStores[key] = store
            duplicateObservers[key] = store.objectWillChange.sink { [weak self] _ in
                let model = self
                Task { @MainActor in model?.objectWillChange.send() }
            }
        }
        store.updateContext(root: root, focus: session.focus)
        if !store.hasResults && !store.isRunning {
            store.start()
        }
    }

    /// Search Again: searches the chosen scope and options in the scan already in memory.
    func rescanDuplicates() {
        guard let store = currentDuplicates, let session = sessions[store.sessionKey], let root = session.root else { return }
        store.updateContext(root: root, focus: session.focus)
        store.start()
    }

    func closeDuplicates() {
        detailMode = .browse
    }

    /// Asks to move the picked copies to the Vault, through the normal delete sheet.
    func beginDuplicateDeletion(_ paths: Set<String>) {
        guard !browseDeletionRunning, pendingBrowseDeletion == nil,
              let store = currentDuplicates, let session = sessions[store.sessionKey], let root = session.root else { return }
        let nodes = paths.sorted().compactMap { root.node(withID: $0) }
        guard !nodes.isEmpty else { return }
        var plan = DeletionPlanner.plan(nodes: nodes, isPhone: false)
        plan.items.removeAll { $0.entry.relativePath.isEmpty }
        guard !plan.isEmpty else { return }
        deletionMode = .vault
        pendingBrowseDeletion = plan
    }

    /// Safety verdicts for the Mac items in a delete, keyed by item ID. Phone items get none.
    func safetyVerdicts(for plan: DeletionPlan) -> [String: SafetyVerdict] {
        var verdicts: [String: SafetyVerdict] = [:]
        for item in plan.items where !item.isPhone {
            verdicts[item.id] = safety.classifyForDeletion(item.entry.side.url.standardizedFileURL.path)
        }
        return verdicts
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

/// Binding that applies writes on the next main-actor turn so a Table or List
/// updating its selection during a view refresh doesn't publish in that turn.
func deferredBinding<Value: Equatable>(_ source: Binding<Value>) -> Binding<Value> {
    Binding(
        get: { source.wrappedValue },
        set: { newValue in
            guard source.wrappedValue != newValue else { return }
            Task { @MainActor in
                source.wrappedValue = newValue
            }
        }
    )
}

/// Hands progress values from background threads to the main queue.
///
/// Only the newest value matters, so updates are coalesced: while one delivery is queued on the
/// main queue, newer values just replace the pending one. Delivery uses the main dispatch queue
/// rather than a Swift concurrency task, so it isn't starved when the cooperative thread pool is busy.
final class MainQueueRelay<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Value?
    private var scheduled = false
    private let deliver: @MainActor (Value) -> Void

    init(deliver: @escaping @MainActor (Value) -> Void) {
        self.deliver = deliver
    }

    func post(_ value: Value) {
        lock.lock()
        latest = value
        let shouldSchedule = !scheduled
        scheduled = true
        lock.unlock()
        guard shouldSchedule else { return }
        DispatchQueue.main.async { [self] in
            lock.lock()
            let value = latest
            latest = nil
            scheduled = false
            lock.unlock()
            guard let value else { return }
            MainActor.assumeIsolated {
                deliver(value)
            }
        }
    }
}
