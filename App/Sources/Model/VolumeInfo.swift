import Foundation
import AppKit
import Darwin

/// A mounted volume shown in the sidebar.
struct VolumeInfo: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let totalCapacity: Int64?
    let availableCapacity: Int64?
    let isInternal: Bool
    let isRemovable: Bool
    let isEjectable: Bool
    let isRootFileSystem: Bool
    let isReadOnly: Bool

    var usedCapacity: Int64? {
        guard let total = totalCapacity, let available = availableCapacity else { return nil }
        return max(0, total - available)
    }

    var usedFraction: Double? {
        guard let total = totalCapacity, total > 0, let used = usedCapacity else { return nil }
        return Double(used) / Double(total)
    }

    var symbolName: String {
        if isRootFileSystem { return "internaldrive" }
        if isRemovable || isEjectable { return "externaldrive" }
        return isInternal ? "internaldrive" : "externaldrive"
    }
}

enum VolumeLister {
    /// Mounted, browsable volumes. Hidden system volumes (Preboot, VM, Recovery, the Data volume's
    /// own mount) are skipped; the startup disk is scanned from "/" where APFS firmlinks join it.
    static func mountedVolumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsRootFileSystemKey,
            .volumeIsBrowsableKey, .volumeIsReadOnlyKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        var volumes: [VolumeInfo] = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.volumeIsBrowsable == false { return nil }
            let name = values?.volumeLocalizedName ?? values?.volumeName ?? url.lastPathComponent
            return VolumeInfo(
                url: url,
                name: name,
                totalCapacity: values?.volumeTotalCapacity.map(Int64.init),
                availableCapacity: values?.volumeAvailableCapacity.map(Int64.init),
                isInternal: values?.volumeIsInternal ?? false,
                isRemovable: values?.volumeIsRemovable ?? false,
                isEjectable: values?.volumeIsEjectable ?? false,
                isRootFileSystem: values?.volumeIsRootFileSystem ?? false,
                isReadOnly: values?.volumeIsReadOnly ?? false
            )
        }
        // Startup disk first, then internal, then external; alphabetical within a group.
        volumes.sort { a, b in
            if a.isRootFileSystem != b.isRootFileSystem { return a.isRootFileSystem }
            if a.isInternal != b.isInternal { return a.isInternal }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return volumes
    }
}

/// Checks whether the app can read locations that need Full Disk Access.
enum FullDiskAccess {
    /// The TCC database folder is readable only with Full Disk Access.
    static func isGranted() -> Bool {
        let probe = "/Library/Application Support/com.apple.TCC"
        guard let handle = opendir(probe) else {
            return false
        }
        closedir(handle)
        return true
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    static func openSettings() {
        NSWorkspace.shared.open(settingsURL)
    }
}

extension VolumeInfo {
    /// Mounted installer/disk-image volumes: read-only, ejectable, mounted under /Volumes.
    /// Typical examples are the DMGs of downloaded apps (Disk Inventory X, OpenMTP, …).
    var isDiskImage: Bool {
        guard !isRootFileSystem else { return false }
        return isReadOnly && (isEjectable || isRemovable) && url.path.hasPrefix("/Volumes/")
    }
}
