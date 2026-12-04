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

    var scanPath: String? {
        switch self {
        case .volume(let path), .folder(let path): return path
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
        didSet { resortAll() }
    }
    @Published var sort = FileNodeSort(field: .size, ascending: false) {
        didSet { resortAll() }
    }

    @Published var fullDiskAccessGranted = true
    /// Mounted read-only disk images are hidden from the sidebar unless this is on.
    @Published var showDiskImages = UserDefaults.standard.bool(forKey: "SpaceMap.showDiskImages") {
        didSet { UserDefaults.standard.set(showDiskImages, forKey: "SpaceMap.showDiskImages") }
    }

    var diskImageVolumes: [VolumeInfo] { volumes.filter(\.isDiskImage) }

    private let chosenFoldersDefaultsKey = "SpaceMap.chosenFolders"
    private var sessionObservers: [String: AnyCancellable] = [:]
    var comparisonObservers: [UUID: AnyCancellable] = [:]

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: chosenFoldersDefaultsKey) ?? []
        chosenFolders = saved.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: Current browse session

    var currentSession: ScanSession? {
        guard let path = sidebarSelection?.scanPath else { return nil }
        return sessions[Self.key(forPath: path)]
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
            currentSession?.selectedIDs = newValue
            objectWillChange.send()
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
        guard let root = scanRoot else { return nil }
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
        }
    }

    /// Nested ObservableObjects don't notify views that observe only AppModel, so forward their changes.
    private func observe(_ session: ScanSession) {
        sessionObservers[session.id] = session.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    func observe(_ comparison: CompareSession) {
        comparisonObservers[comparison.id] = comparison.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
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
        session.task = Task { [weak self, weak session] in
            do {
                let scanResult = try await DiskScanner().scan(root: url) { progress in
                    Task { @MainActor [weak session] in
                        guard let session, session.generation == generation, session.phase == .scanning else { return }
                        session.progress = progress
                    }
                }
                guard let session, session.generation == generation else { return }
                scanResult.root.sortRecursively(sort, mode: mode)
                session.result = scanResult
                session.progress = scanResult.progress
                session.scannedAt = Date()
                if session.focusID == nil || scanResult.root.node(withID: session.focusID ?? "") == nil {
                    session.focusID = scanResult.root.id
                }
                session.selectedIDs = session.selectedIDs.filter { scanResult.root.node(withID: $0) != nil }
                session.treeRevision += 1
                session.phase = .finished
                self?.fullDiskAccessGranted = FullDiskAccess.isGranted()
            } catch is CancellationError {
                guard let session, session.generation == generation else { return }
                // Keep showing the previous result if there is one.
                session.phase = session.result == nil ? .cancelled : .finished
            } catch {
                guard let session, session.generation == generation else { return }
                session.phase = session.result == nil ? .failed(error.localizedDescription) : .finished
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
        objectWillChange.send()
    }

    func focusParent() {
        guard let session = currentSession, let focus = session.focus, let parent = focus.parent else { return }
        session.selectedIDs = [focus.id]
        session.focusID = parent.id
        objectWillChange.send()
    }

    func select(_ node: FileNode?) {
        guard let session = currentSession else { return }
        session.selectedIDs = node.map { [$0.id] } ?? []
        objectWillChange.send()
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

    func revealInFinder(_ node: FileNode) {
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.url.path, forType: .string)
    }
}
