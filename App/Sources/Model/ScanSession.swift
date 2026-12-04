import Foundation
import SpaceMapKit

/// One scan of a drive or folder, kept so switching sidebar items doesn't rescan.
@MainActor
final class ScanSession: ObservableObject, Identifiable {
    /// Standardized path of the scanned root.
    let id: String
    let url: URL

    @Published var phase: ScanPhase = .idle
    @Published var result: ScanResult?
    @Published var progress = ScanProgress()
    /// When the last completed scan finished.
    @Published var scannedAt: Date?

    /// The folder whose children the treemap shows.
    @Published var focusID: String?
    /// Selected item in the outline / treemap.
    @Published var selectedIDs: Set<String> = []
    /// Bumped whenever the tree is re-sorted so views refresh (FileNode is a class).
    @Published var treeRevision = 0

    var task: Task<Void, Never>?
    var generation = 0

    init(url: URL) {
        self.url = url.standardizedFileURL
        self.id = self.url.path
    }

    var root: FileNode? { result?.root }
    var isScanning: Bool { phase == .scanning }

    var focus: FileNode? {
        guard let root else { return nil }
        guard let focusID else { return root }
        return root.node(withID: focusID) ?? root
    }

    var selectedNode: FileNode? {
        guard let root, let id = selectedIDs.first else { return nil }
        return root.node(withID: id)
    }

    var displayName: String {
        url.path == "/" ? "Startup Disk" : url.lastPathComponent
    }
}
