import Foundation

/// Options for `MTPScanner`.
public struct MTPScanOptions: Sendable, Hashable {
    /// Use GetObjectPropList to fetch a whole folder's metadata in a few transactions instead of one
    /// GetObjectInfo per object. Only used when the device lists the operation as supported.
    public var usePropList = true
    /// Folders with this many objects or fewer use GetObjectInfo (cheaper than four property lists).
    public var propListMinimumObjects = 5
    /// Time allowed for one property list. A phone building the list for a 20,000-photo camera
    /// folder can take a while.
    public var propListTimeout: TimeInterval = 120
    public var transactionTimeout: TimeInterval = 30
    /// Guards against a device reporting a folder cycle.
    public var maxDepth = 128

    public init() {}
}

/// Counters describing how a scan talked to the device.
public struct MTPScanStats: Sendable, Hashable {
    public var folderListings = 0
    public var propListRequests = 0
    public var propListFailures = 0
    public var objectInfoRequests = 0
    public var largeSizeRequests = 0
    /// Whether property lists were still enabled when the scan finished.
    public var propListEnabledAtEnd = false

    public init() {}
}

public struct MTPScanOutcome: @unchecked Sendable {
    public let result: ScanResult
    public let stats: MTPScanStats
}

/// Builds a `FileNode` tree for one storage on an MTP device.
///
/// Sizes come from object metadata, never from reading file contents. MTP has no separate
/// "size on disk", so both of a node's sizes are the object size.
///
/// Every folder is listed with GetObjectHandles (the source of truth for what exists). Metadata
/// then comes from GetObjectPropList, one request per property for the whole folder, falling
/// back to GetObjectInfo for anything the list left out or when the device can't do lists.
public struct MTPScanner {
    public var options: MTPScanOptions

    public init(options: MTPScanOptions = MTPScanOptions()) {
        self.options = options
    }

    /// Properties fetched per folder. Asking for each one separately avoids "all properties",
    /// which makes Android look up music metadata for every audio file.
    static let listedProperties: [UInt16] = [
        MTPObjectProperty.objectFileName,
        MTPObjectProperty.objectFormat,
        MTPObjectProperty.objectSize,
        MTPObjectProperty.dateModified,
    ]

    /// Scans `storage` synchronously. Run it on the connection's queue.
    ///
    /// - Parameters:
    ///   - rootURL: URL for the root node; children get path components appended. Use
    ///     `MTPLocation.url(deviceKey:storage:)` so the result can't be mistaken for a local file.
    ///   - isCancelled: polled between transactions; when it returns true the scan throws `CancellationError`.
    public func scan(
        session: MTPSession,
        deviceInfo: MTPDeviceInfo?,
        storage: MTPStorageInfo,
        rootURL: URL,
        isCancelled: () -> Bool = { false },
        progress: ((ScanProgress) -> Void)? = nil
    ) throws -> MTPScanOutcome {
        let start = Date()
        var stats = MTPScanStats()
        var scanProgress = ScanProgress()
        var lastReport = Date.distantPast
        var unreadablePaths: [String] = []

        let canPropList = options.usePropList && (deviceInfo?.supports(MTPOperation.getObjectPropList) ?? false)
        let canPropValue = deviceInfo?.supports(MTPOperation.getObjectPropValue) ?? false
        var propListEnabled = canPropList

        let root = FileNode(url: rootURL, name: storage.displayName, kind: .directory,
                            deviceID: UInt64(storage.storageID), inode: 0)

        struct Pending {
            let node: FileNode
            let handle: UInt32 // MTPHandle.root for the storage root
            let depth: Int
        }
        var stack = [Pending(node: root, handle: MTPHandle.root, depth: 0)]
        var visitedFolders = Set<UInt32>()

        func report(force: Bool) {
            guard let progress else { return }
            let now = Date()
            if force || now.timeIntervalSince(lastReport) >= 0.15 {
                lastReport = now
                progress(scanProgress)
            }
        }

        func noteUnreadable(_ node: FileNode) {
            node.isReadable = false
            scanProgress.unreadableItems += 1
            if unreadablePaths.count < ScanState.maxRecordedUnreadablePaths {
                unreadablePaths.append(node.url.path)
            }
        }

        while let folder = stack.popLast() {
            if isCancelled() { throw CancellationError() }
            let isRoot = folder.handle == MTPHandle.root

            // 1. What's in the folder.
            let handles: [UInt32]
            do {
                stats.folderListings += 1
                handles = try session.getObjectHandles(storageID: storage.storageID, parent: folder.handle,
                                                       timeout: options.transactionTimeout)
            } catch let error as MTPError where !error.breaksSession && !isRoot {
                noteUnreadable(folder.node)
                scanProgress.directoriesScanned += 1
                continue
            }
            let children = handles.filter { $0 != folder.handle && $0 != 0 && $0 != MTPHandle.root }

            // 2. Their metadata, in bulk if possible.
            var metadata: [UInt32: ObjectMetadata] = [:]
            if propListEnabled && children.count >= options.propListMinimumObjects {
                // Handle 0 with depth 1 is the storage root level (all storages; filtered below by handle).
                let listHandle: UInt32 = isRoot ? 0 : folder.handle
                var listFailed = false
                for property in Self.listedProperties {
                    if isCancelled() { throw CancellationError() }
                    do {
                        stats.propListRequests += 1
                        let entries = try session.getObjectPropList(handle: listHandle, property: UInt32(property),
                                                                    depth: 1, timeout: options.propListTimeout)
                        for entry in entries where entry.property == property {
                            metadata[entry.handle, default: ObjectMetadata()].apply(entry)
                        }
                    } catch let error as MTPError where !error.breaksSession {
                        stats.propListFailures += 1
                        listFailed = true
                        if Self.propListUnsupported(error) || stats.propListFailures >= 3 {
                            propListEnabled = false
                        }
                        break
                    }
                }
                if listFailed { metadata.removeAll() }
                // A list that covered none of a big folder's children is useless on this device.
                if !listFailed, children.count >= 8, !children.contains(where: { metadata[$0]?.isComplete == true }) {
                    stats.propListFailures += 1
                    if stats.propListFailures >= 2 { propListEnabled = false }
                }
            }

            // 3. Build the child nodes.
            var usedComponents = Set<String>()
            var files = 0
            var bytes: Int64 = 0
            for handle in children {
                if isCancelled() { throw CancellationError() }
                var meta = metadata[handle] ?? ObjectMetadata()
                var readable = true
                if !meta.isComplete {
                    do {
                        stats.objectInfoRequests += 1
                        let info = try session.getObjectInfo(handle)
                        meta.fill(from: info)
                    } catch let error as MTPError where !error.breaksSession {
                        readable = false
                    }
                }
                if readable, !meta.isFolder, meta.size == nil, canPropValue {
                    // Object is 4 GiB or larger: ObjectInfo's 32-bit size is 0xFFFFFFFF.
                    stats.largeSizeRequests += 1
                    if let value = try? session.getObjectPropValue(handle: handle, property: MTPObjectProperty.objectSize,
                                                                   dataType: MTPDataType.uint64),
                       let size = value.uint64 {
                        meta.size = size
                    }
                }

                let name = meta.displayName(handle: handle)
                var component = name.replacingOccurrences(of: "/", with: "∕")
                if component.isEmpty || component == "." || component == ".." { component = "Object \(handle)" }
                if usedComponents.contains(component) {
                    // MTP allows two objects with the same name in a folder; keep their IDs distinct.
                    component = "\(component) (#\(handle))"
                }
                usedComponents.insert(component)

                let isFolder = readable && meta.isFolder
                let node = FileNode(url: folder.node.url.appendingPathComponent(component),
                                    name: name, kind: readable ? (isFolder ? .directory : .file) : .other,
                                    deviceID: UInt64(storage.storageID), inode: UInt64(handle))
                node.modificationDate = meta.modified
                folder.node.append(child: node)

                if !readable {
                    noteUnreadable(node)
                } else if isFolder {
                    if visitedFolders.insert(handle).inserted, folder.depth + 1 <= options.maxDepth {
                        stack.append(Pending(node: node, handle: handle, depth: folder.depth + 1))
                    }
                } else {
                    // Sizes over Int64.max can't be real; clamp rather than trap.
                    let size = Int64(clamping: meta.size ?? UInt64(UInt32.max))
                    node.ownLogicalSize = size
                    node.ownAllocatedSize = size
                    files += 1
                    bytes += size
                }
            }

            scanProgress.filesScanned += files
            scanProgress.logicalBytes += bytes
            scanProgress.allocatedBytes += bytes
            scanProgress.directoriesScanned += 1
            scanProgress.currentPath = folder.node.url.path
            report(force: false)
        }

        stats.propListEnabledAtEnd = propListEnabled
        root.aggregate()
        report(force: true)
        let result = ScanResult(root: root, progress: scanProgress, duration: Date().timeIntervalSince(start),
                                unreadablePaths: unreadablePaths, permissionDeniedCount: 0)
        return MTPScanOutcome(result: result, stats: stats)
    }

    /// Re-lists the direct children of `folder` without walking the whole storage.
    ///
    /// Objects whose handle is still present keep their existing node (and a folder keeps its
    /// already-scanned descendants). New objects are added; ones that disappeared are dropped.
    /// Then totals are walked back up to the root. Used after a copy, move or delete so a
    /// phone comparison doesn't need a full minute-long rescan.
    public func refreshChildren(of folder: FileNode, handle: UInt32, session: MTPSession,
                                storage: MTPStorageInfo, canPropValue: Bool = true,
                                isCancelled: () -> Bool = { false }) throws {
        if isCancelled() { throw CancellationError() }
        let parentHandle = handle == 0 ? MTPHandle.root : handle
        let handles = try session.getObjectHandles(storageID: storage.storageID, parent: parentHandle,
                                                   timeout: options.transactionTimeout)
        let children = handles.filter { $0 != handle && $0 != 0 && $0 != MTPHandle.root }

        var existing: [UInt32: FileNode] = [:]
        for child in folder.children {
            existing[UInt32(truncatingIfNeeded: child.inode)] = child
        }

        var next: [FileNode] = []
        var used = Set<String>()
        for objectHandle in children {
            if isCancelled() { throw CancellationError() }
            if let kept = existing[objectHandle] {
                next.append(kept)
                used.insert(kept.url.lastPathComponent)
                continue
            }
            let info = try session.getObjectInfo(objectHandle)
            var size = info.size
            if size == nil, canPropValue, !info.isFolder {
                if case .unsigned(let big) = try? session.getObjectPropValue(handle: objectHandle,
                                                                           property: MTPObjectProperty.objectSize,
                                                                           dataType: MTPDataType.uint64) {
                    size = big
                }
            }
            let name = info.filename.isEmpty ? "Object \(objectHandle)" : info.filename
            var component = name.replacingOccurrences(of: "/", with: "∕")
            if component.isEmpty || component == "." || component == ".." { component = "Object \(objectHandle)" }
            if used.contains(component) { component = "\(component) (#\(objectHandle))" }
            used.insert(component)
            let isFolder = info.isFolder
            let node = FileNode(url: folder.url.appendingPathComponent(component), name: name,
                                kind: isFolder ? .directory : .file,
                                deviceID: UInt64(storage.storageID), inode: UInt64(objectHandle))
            node.modificationDate = MTPDateTime.parse(info.modificationDate) ?? MTPDateTime.parse(info.captureDate)
            if !isFolder {
                let bytes = Int64(clamping: size ?? 0)
                node.ownLogicalSize = bytes
                node.ownAllocatedSize = bytes
            }
            node.aggregate()
            next.append(node)
        }
        folder.replaceChildren(next)
    }

    /// Responses meaning "this device can't do property lists this way", as opposed to a
    /// problem with one folder.
    static func propListUnsupported(_ error: MTPError) -> Bool {
        guard let code = error.responseCode else { return true } // malformed data
        switch code {
        case MTPResponseCode.operationNotSupported, MTPResponseCode.parameterNotSupported,
             MTPResponseCode.specificationByDepthUnsupported, MTPResponseCode.specificationByGroupUnsupported,
             MTPResponseCode.invalidObjectPropCode, MTPResponseCode.objectPropNotSupported,
             MTPResponseCode.invalidCodeFormat, MTPResponseCode.invalidParameter:
            return true
        default:
            return false
        }
    }
}

/// Metadata for one object, merged from property lists and/or ObjectInfo.
struct ObjectMetadata {
    var filename: String?
    var format: UInt16?
    var size: UInt64?
    var modified: Date?
    var sizeKnownLarge = false

    var isFolder: Bool { format == MTPObjectFormat.association }

    /// Enough to place the object in the tree without asking again.
    var isComplete: Bool {
        guard filename != nil, let format else { return false }
        return format == MTPObjectFormat.association || size != nil
    }

    mutating func apply(_ entry: MTPPropListEntry) {
        switch entry.property {
        case MTPObjectProperty.objectFileName:
            if let s = entry.value.stringValue { filename = s }
        case MTPObjectProperty.objectFormat:
            if let v = entry.value.uint64 { format = UInt16(truncatingIfNeeded: v) }
        case MTPObjectProperty.objectSize:
            if let v = entry.value.uint64 { size = v }
        case MTPObjectProperty.dateModified:
            if let s = entry.value.stringValue { modified = MTPDateTime.parse(s) }
        default:
            break
        }
    }

    mutating func fill(from info: MTPObjectInfo) {
        if filename == nil || filename?.isEmpty == true { filename = info.filename }
        if format == nil { format = info.objectFormat }
        if size == nil { size = info.size }
        if modified == nil {
            modified = MTPDateTime.parse(info.modificationDate) ?? MTPDateTime.parse(info.captureDate)
        }
    }

    func displayName(handle: UInt32) -> String {
        if let filename, !filename.isEmpty { return filename }
        return "Object \(handle)"
    }
}

/// URLs for MTP scan results. They use their own scheme, so `url.isFileURL` is false and nothing
/// can mistake a phone item for a file on the Mac (Reveal in Finder, Trash). `url.path` reads like
/// a path on the phone: "/Internal shared storage/DCIM/Camera".
public enum MTPLocation {
    public static let scheme = "macdiskmap-mtp"

    public static func url(deviceKey: String, storage: MTPStorageInfo) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = sanitizedHost(deviceKey)
        components.path = "/" + storage.displayName.replacingOccurrences(of: "/", with: "∕")
        return components.url ?? URL(string: "\(scheme)://device/storage")!
    }

    /// Hostnames allow letters, digits and hyphens.
    static func sanitizedHost(_ key: String) -> String {
        let allowed = key.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII ? Character(scalar) : "-"
        }
        let host = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return host.isEmpty ? "device" : host
    }

    public static func isMTP(_ url: URL) -> Bool { url.scheme == scheme }
}
