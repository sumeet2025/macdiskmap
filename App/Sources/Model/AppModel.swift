import Foundation
import SwiftUI
import AppKit
import SpaceMapKit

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
}

@MainActor
final class AppModel: ObservableObject {
    @Published var volumes: [VolumeInfo] = []
    @Published var chosenFolders: [URL] = []
    @Published var sidebarSelection: SidebarItem?

    @Published private(set) var phase: ScanPhase = .idle
    @Published private(set) var scanRoot: URL?
    @Published private(set) var result: ScanResult?
    @Published private(set) var progress = ScanProgress()

    /// The folder whose children the treemap shows.
    @Published private(set) var focusID: String?
    /// Selected item in the outline / treemap.
    @Published var selectedIDs: Set<String> = []

    @Published var sizeMode: SizeMode = .allocated {
        didSet { resort() }
    }
    @Published var sort = FileNodeSort(field: .size, ascending: false) {
        didSet { resort() }
    }
    /// Bumped whenever the tree is re-sorted so views refresh (FileNode is a class).
    @Published private(set) var treeRevision = 0

    @Published var fullDiskAccessGranted = true

    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0

    var root: FileNode? { result?.root }

    var focus: FileNode? {
        guard let root else { return nil }
        guard let focusID else { return root }
        return root.node(withID: focusID) ?? root
    }

    var selectedNode: FileNode? {
        guard let root, let id = selectedIDs.first else { return nil }
        return root.node(withID: id)
    }

    var isScanning: Bool { phase == .scanning }

    // MARK: Volumes

    func refreshVolumes() {
        volumes = VolumeLister.mountedVolumes()
        fullDiskAccessGranted = FullDiskAccess.isGranted()
    }

    // MARK: Scanning

    func scan(url: URL) {
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration

        scanRoot = url
        result = nil
        progress = ScanProgress()
        focusID = nil
        selectedIDs = []
        phase = .scanning

        let sort = self.sort
        let mode = self.sizeMode
        scanTask = Task { [weak self] in
            do {
                let scanResult = try await DiskScanner().scan(root: url) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.scanGeneration == generation, self.phase == .scanning else { return }
                        self.progress = progress
                    }
                }
                guard let self, self.scanGeneration == generation else { return }
                scanResult.root.sortRecursively(sort, mode: mode)
                self.result = scanResult
                self.progress = scanResult.progress
                self.focusID = scanResult.root.id
                self.phase = .finished
                self.fullDiskAccessGranted = FullDiskAccess.isGranted()
            } catch is CancellationError {
                guard let self, self.scanGeneration == generation else { return }
                self.phase = .cancelled
            } catch {
                guard let self, self.scanGeneration == generation else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    func rescan() {
        if let scanRoot { scan(url: scanRoot) }
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder to scan"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !chosenFolders.contains(url) {
            chosenFolders.append(url)
        }
        // The sidebar's selection handler starts the scan when the selection changes.
        let item = SidebarItem.folder(url.path)
        if sidebarSelection == item {
            scan(url: url)
        } else {
            sidebarSelection = item
        }
    }

    // MARK: Navigation and selection

    /// Shows the children of `node` in the treemap (if it is a folder).
    func setFocus(_ node: FileNode) {
        guard node.isDirectory else { return }
        focusID = node.id
    }

    func focusSelected() {
        guard let node = selectedNode else { return }
        if node.isDirectory {
            setFocus(node)
        }
    }

    func focusParent() {
        if let parent = focus?.parent {
            selectedIDs = focus.map { [$0.id] } ?? []
            focusID = parent.id
        }
    }

    func select(_ node: FileNode?) {
        selectedIDs = node.map { [$0.id] } ?? []
    }

    /// The selected item, or the treemap's focus folder when nothing is selected.
    var actionTarget: FileNode? { selectedNode ?? focus }

    private func resort() {
        guard let root else { return }
        root.sortRecursively(sort, mode: sizeMode)
        treeRevision += 1
    }

    // MARK: File actions

    func revealInFinder(_ node: FileNode) {
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    func copyPath(_ node: FileNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.url.path, forType: .string)
    }
}
