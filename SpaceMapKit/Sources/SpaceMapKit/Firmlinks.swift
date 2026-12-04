import Foundation

/// APFS firmlinks make some Data-volume folders appear both at their normal place (for example
/// `/Users`) and under `/System/Volumes/Data` (for example `/System/Volumes/Data/Users`).
/// Scanning both would count those files twice, so the scanner skips the `/System/Volumes/Data`
/// twin when the normal firmlink path is also inside the scan.
enum Firmlinks {
    static let dataVolumeRoot = "/System/Volumes/Data"

    /// Canonical list shipped by macOS: lines of "<firmlink path>\t<data-relative path>".
    static func loadTwinPaths(firmlinksFile: String = "/usr/share/firmlinks") -> Set<String> {
        guard let contents = try? String(contentsOfFile: firmlinksFile, encoding: .utf8) else { return [] }
        return twinPaths(fromFirmlinksFile: contents)
    }

    static func twinPaths(fromFirmlinksFile contents: String) -> Set<String> {
        var twins = Set<String>()
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("#") { continue }
            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 2 else { continue }
            var relative = parts[1].trimmingCharacters(in: .whitespaces)
            while relative.hasPrefix("/") { relative.removeFirst() }
            guard !relative.isEmpty else { continue }
            twins.insert(dataVolumeRoot + "/" + relative)
        }
        return twins
    }

    /// Twins to skip for a scan rooted at `rootPath`: only when the firmlink itself is inside the root,
    /// and the twin is not the root being scanned.
    static func exclusions(forRoot rootPath: String, twins: Set<String>) -> Set<String> {
        var result = Set<String>()
        for twin in twins {
            let firmlink = String(twin.dropFirst(dataVolumeRoot.count)) // e.g. "/Users"
            // The twin is only reachable from "/" through the /System folder.
            let reachesDataVolume = isInside("/System", root: rootPath)
            if reachesDataVolume && isInside(firmlink, root: rootPath) && isInside(twin, root: rootPath) && twin != rootPath {
                result.insert(twin)
            }
        }
        return result
    }

    static func isInside(_ path: String, root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        if path == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }
}

/// Decides whether a child directory is the mount point of another volume.
enum MountBoundary {
    /// A directory is another volume when its device differs from the scan root's device.
    /// This catches mounts anywhere in the tree: /Volumes, cloud-storage/FUSE mounts inside the
    /// home folder, disk images, and snapshots.
    static func isOtherVolume(childDevice: UInt64, rootDevice: UInt64, stayOnOneVolume: Bool) -> Bool {
        stayOnOneVolume && childDevice != rootDevice
    }
}
