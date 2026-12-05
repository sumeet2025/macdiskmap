import Foundation
import SwiftUI
import AppKit
import SpaceMapKit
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

    var scanPath: String? {
        switch self {
        case .volume(let path), .folder(let path): return path
        case .compare, .android: return nil
        }
    }

    /// Key into `AppModel.sessions`.
    var sessionKey: String? {
        switch self {
        case .volume(let path), .folder(let path): return URL(fileURLWithPath: path).standardizedFileURL.path // AppModel.key(forPath:)
        case .android(let key): return key
        case .compare: return nil
        }
    }
}

/// What the detail area shows.
enum DetailMode: Equatable {
    case browse
    case compare(UUID)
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

    @Published var fullDiskAccessGranted = true
    /// Mounted read-only disk images are hidden from the sidebar unless this is on.
    @Published var showDiskImages = UserDefaults.standard.bool(forKey: "SpaceMap.showDiskImages") {
        didSet { UserDefaults.standard.set(showDiskImages, forKey: "SpaceMap.showDiskImages") }
    }

    var diskImageVolumes: [VolumeInfo] { volumes.filter(\.isDiskImage) }

    private let chosenFoldersDefaultsKey = "SpaceMap.chosenFolders"
    private var sessionObservers: [String: AnyCancellable] = [:]
    private var comparisonObservers: [UUID: AnyCancellable] = [:]

    /// Android phones connected over USB (MTP).
    let android: AndroidDeviceStore
    private var androidObserver: AnyCancellable?

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: chosenFoldersDefaultsKey) ?? []
        chosenFolders = saved.map { URL(fileURLWithPath: $0, isDirectory: true) }
        android = AndroidDeviceStore()
        androidObserver = android.objectWillChange
            .sink { [weak self] _ in
                let model = self
                Task { @MainActor in
                    model?.objectWillChange.send()
                }
            }
        android.keepUnpluggedPhone = { [weak self] phoneKey in
            self?.sessions.keys.contains { $0.hasPrefix("mtp:\(phoneKey):") } ?? false
        }
    }

    // MARK: Current browse session

    var currentSession: ScanSession? {
        guard let key = sidebarSelection?.sessionKey else { return nil }
        return sessions[key]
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

    /// The mounted volume that contains the current scan root (longest matching mount path).
    var currentVolume: VolumeInfo? {
        guard let root = scanRoot, root.isFileURL else { return nil }
        let path = root.standardizedFileURL.path
        return volumes
            .filter { Self.pathIsInside(path, root: $0.url.standardizedFileURL.path) }
            .max { $0.url.path.count < $1.url.path.count }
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
        switch item {
        case .compare(let id):
            detailMode = .compare(id)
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
        }
    }

    /// Nested ObservableObjects don't notify views that observe only AppModel, so forward their changes.
    private func observe(_ session: ScanSession) {
        sessionObservers[session.id] = session.objectWillChange
            .sink { [weak self] _ in
                // Defer so a session change that happens during a view update (for example a
                // Table writing its selection) doesn't publish AppModel in the same turn.
                let model = self
                Task { @MainActor in
                    model?.objectWillChange.send()
                }
            }
    }

    private func observe(_ comparison: CompareSession) {
        comparisonObservers[comparison.id] = comparison.objectWillChange
            .sink { [weak self] _ in
                let model = self
                Task { @MainActor in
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
        session.phase = .scanning

        let sort = self.sort
        let mode = self.sizeMode
        let url = session.url
        let phone = session.phone
        let phoneTarget = phone.flatMap { android.scanTarget(for: $0) }
        // Progress callbacks run on scanner worker threads and are @Sendable. Don't capture
        // weak self / weak session (those bindings are `var`) in that closure — yield into
        // a Sendable AsyncStream and hop back to the main actor to mutate the session.
        session.task = Task { @MainActor [weak self] in
            let model = self
            let (stream, continuation) = AsyncStream<ScanProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let consumeProgress = Task { @MainActor in
                for await progress in stream {
                    model?.applyScanProgress(to: session, generation: generation, progress: progress)
                }
            }
            defer { continuation.finish() }
            do {
                let scanResult: ScanResult
                if let phone {
                    guard let target = phoneTarget else { throw MTPError.notConnected }
                    scanResult = try await target.0.scan(storage: target.1, deviceKey: phone.phoneKey) { progress in
                        continuation.yield(progress)
                    }.result
                    model?.android.refreshStorages(phone.phoneKey)
                } else {
                    scanResult = try await DiskScanner().scan(root: url) { progress in
                        continuation.yield(progress)
                    }
                }
                continuation.finish()
                await consumeProgress.value
                model?.finishScan(session, generation: generation, result: scanResult, sort: sort, mode: mode)
            } catch is CancellationError {
                continuation.finish()
                await consumeProgress.value
                // Keep showing the previous result if there is one.
                model?.finishScanInterrupted(session, generation: generation, cancelled: true, message: nil)
            } catch {
                let message = error.localizedDescription
                continuation.finish()
                await consumeProgress.value
                model?.finishScanInterrupted(session, generation: generation, cancelled: false, message: message)
            }
        }
    }

    private func applyScanProgress(to session: ScanSession, generation: Int, progress: ScanProgress) {
        guard session.generation == generation, session.phase == .scanning else { return }
        session.progress = progress
    }

    private func finishScan(_ session: ScanSession, generation: Int, result: ScanResult, sort: FileNodeSort, mode: SizeMode) {
        guard session.generation == generation else { return }
        result.root.sortRecursively(sort, mode: mode)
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
        android.forget(phoneKey)
    }

    func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.url.path, forType: .string)
    }
}


extension AppModel {
    /// Asks for two folders and starts a comparison.
    func chooseFoldersToCompare() {
        guard let left = pickFolder(message: "Choose the LEFT folder to compare") else { return }
        guard let right = pickFolder(message: "Choose the RIGHT folder to compare") else { return }
        startComparison(left: left, right: right)
    }

    private func pickFolder(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = message
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func startComparison(left: URL, right: URL) {
        let session = CompareSession(left: left, right: right)
        comparisons[session.id] = session
        comparisonOrder.append(session.id)
        observe(session)
        sidebarSelection = .compare(session.id)
        detailMode = .compare(session.id)
        runComparison(session)
    }

    var currentComparison: CompareSession? {
        if case .compare(let id) = detailMode { return comparisons[id] }
        return nil
    }

    func runComparison(_ session: CompareSession) {
        session.task?.cancel()
        session.generation += 1
        let generation = session.generation
        session.phase = .comparing
        session.progress = CompareProgress()
        let left = session.leftURL
        let right = session.rightURL
        let options = session.options

        session.task = Task { @MainActor [weak self] in
            let model = self
            let (stream, continuation) = AsyncStream<CompareProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let consumeProgress = Task { @MainActor in
                for await progress in stream {
                    model?.applyCompareProgress(to: session, generation: generation, progress: progress)
                }
            }
            defer { continuation.finish() }
            do {
                let result = try await FolderComparer().compare(left: left, right: right, options: options) { progress in
                    continuation.yield(progress)
                }
                continuation.finish()
                await consumeProgress.value
                model?.finishComparison(session, generation: generation, result: result)
            } catch is CancellationError {
                continuation.finish()
                await consumeProgress.value
                model?.finishComparisonInterrupted(session, generation: generation, cancelled: true, message: nil)
            } catch {
                let message = error.localizedDescription
                continuation.finish()
                await consumeProgress.value
                model?.finishComparisonInterrupted(session, generation: generation, cancelled: false, message: message)
            }
        }
    }

    private func applyCompareProgress(to session: CompareSession, generation: Int, progress: CompareProgress) {
        guard session.generation == generation, session.phase == .comparing else { return }
        session.progress = progress
    }

    private func finishComparison(_ session: CompareSession, generation: Int, result: CompareResult) {
        guard session.generation == generation else { return }
        session.result = result
        session.phase = .finished
        session.rebuildDisplayTree()
    }

    private func finishComparisonInterrupted(_ session: CompareSession, generation: Int, cancelled: Bool, message: String?) {
        guard session.generation == generation else { return }
        if session.result != nil {
            session.phase = .finished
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
        comparisons[id] = nil
        comparisonOrder.removeAll { $0 == id }
        comparisonObservers[id] = nil
        if sidebarSelection == .compare(id) {
            sidebarSelection = nil
            detailMode = .browse
        }
    }

    func swapComparisonSides(_ session: CompareSession) {
        swap(&session.leftURL, &session.rightURL)
        runComparison(session)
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
