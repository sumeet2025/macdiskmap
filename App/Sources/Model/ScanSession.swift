import Foundation
import MacDiskMapKit

/// One scan of a drive or folder, kept so switching sidebar items doesn't rescan.
@MainActor
final class ScanSession: ObservableObject, Identifiable {
    /// Standardized path of the scanned root, or `PhoneStorageRef.sessionKey` for a phone.
    let id: String
    let url: URL
    /// Set when this scans an Android phone's storage over MTP; `url` is then not a file URL.
    let phone: PhoneStorageRef?
    private let phoneStorageName: String?
    /// Set when this scans an iPhone/iPad's Camera Roll over AFC (read-only); `url` is then not a file URL.
    let iosDeviceID: String?

    @Published var phase: ScanPhase = .idle
    @Published var result: ScanResult?
    @Published var progress = ScanProgress()
    /// When the last completed scan finished.
    @Published var scannedAt: Date?
    /// When the current (or most recent) scan of this session started, for the elapsed timer.
    @Published var scanStartedAt: Date?

    /// The folder whose children the treemap shows.
    @Published var focusID: String?
    /// Selected item in the outline / treemap.
    @Published var selectedIDs: Set<String> = []
    /// What the Show menu shows for this scan. Only used for local Mac scans.
    @Published var cleanupFilter: CleanupFilter = .all
    /// The applied filter, or nil when showing everything (or while a Duplicates filter waits for a search).
    @Published var cleanupResult: CleanupFilterResult?
    /// True while the filter is being worked out.
    @Published var cleanupFilterWorking = false

    /// Bumped whenever the tree is re-sorted so views refresh (FileNode is a class).
    @Published var treeRevision = 0

    /// The safe-to-clean items worked out for the reclaim card, kept so switching to another
    /// drive and back doesn't work them out again.
    @Published var cachedSafeItems: [ReclaimItem]?
    /// The `treeRevision` and size mode the cached items were worked out for.
    var cachedSafeItemsRevision: Int?
    var cachedSafeItemsSizeMode: SizeMode?
    /// The revision and size mode a safe-to-clean check is currently running for, so a second
    /// card for the same scan doesn't start it again.
    var safeItemsInProgress: String?

    func safeItemsCacheKey(sizeMode: SizeMode) -> String {
        "\(treeRevision)|\(sizeMode.rawValue)"
    }

    /// The cached safe-to-clean items, if they match the current tree and size mode.
    func cachedSafeItems(sizeMode: SizeMode) -> [ReclaimItem]? {
        guard let cachedSafeItems, cachedSafeItemsRevision == treeRevision, cachedSafeItemsSizeMode == sizeMode else { return nil }
        return cachedSafeItems
    }

    var task: Task<Void, Never>?
    var generation = 0

    init(url: URL) {
        self.url = url.standardizedFileURL
        self.id = self.url.path
        self.phone = nil
        self.phoneStorageName = nil
        self.iosDeviceID = nil
    }

    init(phone: PhoneStorageRef, storage: MTPStorageInfo) {
        self.url = MTPLocation.url(deviceKey: phone.phoneKey, storage: storage)
        self.id = phone.sessionKey
        self.phone = phone
        self.phoneStorageName = storage.displayName
        self.iosDeviceID = nil
    }

    init(iosDevice udid: String) {
        self.url = IOSLocation.url(deviceKey: udid, name: "Camera Roll")
        self.id = IOSDeviceEntry.cameraSessionKey(udid)
        self.phone = nil
        self.phoneStorageName = "Camera Roll"
        self.iosDeviceID = udid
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
        if let phoneStorageName { return phoneStorageName }
        return url.path == "/" ? "Startup Disk" : url.lastPathComponent
    }
}
