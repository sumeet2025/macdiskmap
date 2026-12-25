import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What "delete" does for an item on the Mac.
public enum DeletionMode: String, CaseIterable, Sendable, Codable {
    /// Move into the vault on the same volume; undo any time until it's purged.
    case vault
    /// Move to the macOS Trash.
    case trash
    /// Remove right away. Can't be undone.
    case permanent
}

/// How long items stay in the vault before they're purged for good.
public enum VaultRetention: Int, CaseIterable, Sendable, Codable, Identifiable {
    case oneDay = 1
    case threeDays = 3
    case sevenDays = 7
    case fourteenDays = 14
    case thirtyDays = 30
    case never = 0

    public static let standard: VaultRetention = .sevenDays

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .never: return "Never"
        case .oneDay: return "1 day"
        default: return "\(rawValue) days"
        }
    }

    /// nil for `.never`.
    public var interval: TimeInterval? {
        self == .never ? nil : TimeInterval(rawValue) * 86_400
    }
}

/// One item sitting in a vault.
public struct VaultItem: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    /// Items deleted together share a batch, so one Undo puts them all back.
    public var batchID: UUID
    /// Where the item was when it was deleted. Re-based on load when a volume mounts under a new name.
    public var originalPath: String
    /// `originalPath` relative to the volume the vault is on (no leading slash).
    public var volumeRelativePath: String
    public var deletedAt: Date
    public var size: Int64
    public var isDirectory: Bool
    /// The vault folder this item is in. Set when the manifest is read.
    public var vaultRoot: String

    public init(id: UUID = UUID(), batchID: UUID, originalPath: String, volumeRelativePath: String,
                deletedAt: Date, size: Int64, isDirectory: Bool, vaultRoot: String) {
        self.id = id
        self.batchID = batchID
        self.originalPath = originalPath
        self.volumeRelativePath = volumeRelativePath
        self.deletedAt = deletedAt
        self.size = size
        self.isDirectory = isDirectory
        self.vaultRoot = vaultRoot
    }

    public var name: String { (originalPath as NSString).lastPathComponent }
    public var originalFolder: String { (originalPath as NSString).deletingLastPathComponent }
    /// `<vault>/items/<id>`: one folder per item so names never collide.
    public var containerPath: String { vaultRoot + "/items/" + id.uuidString }
    public var storedPath: String { containerPath + "/" + name }

    public func expiresAt(_ retention: VaultRetention) -> Date? {
        retention.interval.map { deletedAt.addingTimeInterval($0) }
    }

    /// Whole days left before purge, rounded up (0 when it's due). nil for `.never`.
    public func daysLeft(_ retention: VaultRetention, now: Date) -> Int? {
        guard let expiry = expiresAt(retention) else { return nil }
        let seconds = expiry.timeIntervalSince(now)
        return seconds <= 0 ? 0 : Int((seconds / 86_400).rounded(.up))
    }
}

public enum VaultError: Error, LocalizedError, Equatable, Sendable {
    case notFound(String)
    case alreadyInVault(String)
    case noVaultLocation(String)
    case differentVolume(String)
    case cannotCreateVault(String, String)
    case moveFailed(String, String)
    case originalExists(String)
    case manifest(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "“\((path as NSString).lastPathComponent)” isn't there any more."
        case .alreadyInVault(let path):
            return "“\((path as NSString).lastPathComponent)” is already in the Vault."
        case .noVaultLocation(let path):
            return "There's nowhere on this volume to keep a vault for “\((path as NSString).lastPathComponent)”."
        case .differentVolume(let path):
            return "“\((path as NSString).lastPathComponent)” is on a different volume from its vault, so it can't be moved there quickly. Use Move to Trash instead."
        case .cannotCreateVault(let path, let reason):
            return "Couldn't create the vault at \(path): \(reason). Use Move to Trash instead."
        case .moveFailed(let path, let reason):
            return "Couldn't move “\((path as NSString).lastPathComponent)”: \(reason)."
        case .originalExists(let path):
            return "Something named “\((path as NSString).lastPathComponent)” is already in that folder."
        case .manifest(let reason):
            return "Couldn't update the vault's list: \(reason)."
        }
    }
}

/// What to do when restoring onto a path that's taken again.
public enum RestoreConflict: Sendable {
    case fail
    /// Restore as "name (restored).ext" beside the existing item.
    case keepBoth
}

/// Works out which vault an item belongs to: the home vault on the startup disk, or a vault at
/// the top of whichever other volume the item is on, so moving in is always a rename.
public struct VaultLocator: Sendable {
    public static let folderName = ".MacDiskMapVault"

    public struct Location: Equatable, Sendable {
        public var vaultRoot: String
        /// Mount point the vault's relative paths start from ("/" for the home vault).
        public var volumeRoot: String
    }

    public let homeDirectory: String
    private let deviceOf: @Sendable (String) -> UInt64?

    public init(homeDirectory: String = NSHomeDirectory(), deviceOf: (@Sendable (String) -> UInt64?)? = nil) {
        self.homeDirectory = VaultLocator.clean(homeDirectory)
        self.deviceOf = deviceOf ?? { path in
            let (status, info) = POSIX.lstatPath(path)
            return status == 0 ? POSIX.deviceID(info) : nil
        }
    }

    public var homeVaultRoot: String { Self.join(homeDirectory, Self.folderName) }

    public func location(for path: String) -> Location? {
        let path = Self.clean(path)
        guard path != "/", let device = deviceOf(path) else { return nil }
        if let home = deviceOf(homeDirectory), home == device {
            return Location(vaultRoot: homeVaultRoot, volumeRoot: "/")
        }
        // Climb while the parent is still on the same device; the last such folder is the mount point.
        var mount = path
        var current = (path as NSString).deletingLastPathComponent
        while let d = deviceOf(current), d == device {
            mount = current
            if current == "/" { break }
            current = (current as NSString).deletingLastPathComponent
        }
        // The item is itself a mount point: there's no folder above it on that volume.
        guard mount != path else { return nil }
        return Location(vaultRoot: Self.join(mount, Self.folderName), volumeRoot: mount)
    }

    /// The volume a vault's relative paths start from.
    func volumeRoot(forVault vaultRoot: String) -> String {
        vaultRoot == homeVaultRoot ? "/" : (vaultRoot as NSString).deletingLastPathComponent
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }

    static func clean(_ path: String) -> String {
        var p = URL(fileURLWithPath: path).standardizedFileURL.path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    static func relative(_ path: String, to root: String) -> String {
        if root == "/" { return String(path.drop { $0 == "/" }) }
        guard path.hasPrefix(root + "/") else { return String(path.drop { $0 == "/" }) }
        return String(path.dropFirst(root.count + 1))
    }
}

/// Every vault MacDiskMap has used, with a manifest in each. Thread-safe.
public final class Vault: @unchecked Sendable {
    private struct Manifest: Codable {
        var version = 1
        var items: [VaultItem] = []
    }

    public let locator: VaultLocator
    public let registryURL: URL
    public let volumesDirectory: String
    private let now: @Sendable () -> Date
    private let lock = NSRecursiveLock()
    private let fileManager = FileManager.default

    public init(locator: VaultLocator = VaultLocator(), registryURL: URL = Vault.defaultRegistryURL,
                volumesDirectory: String = "/Volumes",
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.locator = locator
        self.registryURL = registryURL
        self.volumesDirectory = VaultLocator.clean(volumesDirectory)
        self.now = now
    }

    /// ~/Library/Application Support/MacDiskMap/vaults.json
    public static var defaultRegistryURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("MacDiskMap", isDirectory: true).appendingPathComponent("vaults.json")
    }

    // MARK: Moving in

    /// Moves `url` into its volume's vault with a rename. `size` is what to show for it; when nil
    /// it's measured (allocated bytes) first.
    @discardableResult
    public func moveToVault(_ url: URL, size: Int64? = nil, batch: UUID) throws -> VaultItem {
        let path = VaultLocator.clean(url.path)
        if path.split(separator: "/").contains(where: { $0 == VaultLocator.folderName }) {
            throw VaultError.alreadyInVault(path)
        }
        let (status, info) = POSIX.lstatPath(path)
        guard status == 0 else { throw VaultError.notFound(path) }
        guard let location = locator.location(for: path) else { throw VaultError.noVaultLocation(path) }
        let isDirectory = POSIX.kind(of: info.st_mode) == .directory
        let measured = size ?? Self.measure(path)

        lock.lock()
        defer { lock.unlock() }
        try prepare(location.vaultRoot)
        var manifest = try loadManifest(location.vaultRoot)
        let item = VaultItem(batchID: batch,
                             originalPath: path,
                             volumeRelativePath: VaultLocator.relative(path, to: location.volumeRoot),
                             deletedAt: now(),
                             size: measured,
                             isDirectory: isDirectory,
                             vaultRoot: location.vaultRoot)
        do {
            try fileManager.createDirectory(atPath: item.containerPath, withIntermediateDirectories: true)
        } catch {
            throw VaultError.cannotCreateVault(location.vaultRoot, error.localizedDescription)
        }
        if rename(path, item.storedPath) != 0 {
            let code = POSIX.currentErrno
            try? fileManager.removeItem(atPath: item.containerPath)
            if code == EXDEV { throw VaultError.differentVolume(path) }
            throw VaultError.moveFailed(path, POSIX.errorDescription(code))
        }
        manifest.items.append(item)
        do {
            try saveManifest(manifest, root: location.vaultRoot)
        } catch {
            // Never leave an item in the vault without a record of where it came from.
            _ = rename(item.storedPath, path)
            try? fileManager.removeItem(atPath: item.containerPath)
            throw VaultError.manifest(error.localizedDescription)
        }
        register(location.vaultRoot)
        return item
    }

    // MARK: Reading

    /// Everything in every known vault, newest first. Entries whose files have gone missing are dropped.
    public func items() -> [VaultItem] {
        itemsWithErrors().items
    }

    /// Everything in every known vault, newest first, along with any manifest errors encountered.
    public func itemsWithErrors() -> (items: [VaultItem], errors: [String]) {
        lock.lock()
        defer { lock.unlock() }
        var result: [VaultItem] = []
        var errors: [String] = []
        for root in knownRoots() {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            do {
                result.append(contentsOf: try loadItems(root))
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        return (result.sorted { $0.deletedAt > $1.deletedAt }, errors)
    }

    public func items(inBatch batch: UUID) -> [VaultItem] {
        items().filter { $0.batchID == batch }
    }

    public func totalSize() -> Int64 {
        items().reduce(0) { $0 + $1.size }
    }

    /// True when something now sits at the item's original path.
    public func originalPathIsTaken(_ item: VaultItem) -> Bool {
        POSIX.lstatPath(item.originalPath).status == 0
    }

    // MARK: Restoring

    /// Puts an item back where it was, recreating missing parent folders. Returns where it went.
    @discardableResult
    public func restore(_ item: VaultItem, onConflict: RestoreConflict = .fail) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        guard POSIX.lstatPath(item.storedPath).status == 0 else {
            removeFromManifest([item.id], root: item.vaultRoot)
            throw VaultError.notFound(item.originalPath)
        }
        let folder = item.originalFolder
        do {
            try fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true)
        } catch {
            throw VaultError.moveFailed(item.originalPath, error.localizedDescription)
        }
        var destination = item.originalPath
        let maxAttempts = onConflict == .keepBoth ? 16 : 1
        var moved = false
        for _ in 0..<maxAttempts {
            if POSIX.lstatPath(destination).status == 0 {
                guard onConflict == .keepBoth else { throw VaultError.originalExists(destination) }
                let free = Self.restoredName(item.name) { candidate in
                    POSIX.lstatPath(VaultLocator.join(folder, candidate)).status == 0
                }
                destination = VaultLocator.join(folder, free)
            }
            let err = Self.renameExclusive(from: item.storedPath, to: destination)
            if err == 0 {
                moved = true
                break
            }
            if err == EEXIST {
                if onConflict == .fail {
                    throw VaultError.originalExists(destination)
                }
                let free = Self.restoredName(item.name) { candidate in
                    POSIX.lstatPath(VaultLocator.join(folder, candidate)).status == 0
                }
                destination = VaultLocator.join(folder, free)
                continue
            }
            throw VaultError.moveFailed(item.originalPath, POSIX.errorDescription(err))
        }
        if !moved {
            throw VaultError.originalExists(destination)
        }
        try? fileManager.removeItem(atPath: item.containerPath)
        removeFromManifest([item.id], root: item.vaultRoot)
        return URL(fileURLWithPath: destination)
    }

    /// Restores every item from one delete, renaming any that would land on something new.
    public func restore(batch: UUID) -> [(item: VaultItem, result: Result<URL, Error>)] {
        items(inBatch: batch).map { item in
            (item, Result { try restore(item, onConflict: .keepBoth) })
        }
    }

    // MARK: Purging

    /// Removes items for good.
    @discardableResult
    public func purge(_ items: [VaultItem]) -> [VaultItem] {
        lock.lock()
        defer { lock.unlock() }
        var removed: [VaultItem] = []
        for (root, group) in Dictionary(grouping: items, by: \.vaultRoot) {
            var ids: [UUID] = []
            for item in group {
                if POSIX.lstatPath(item.containerPath).status == 0 {
                    do { try fileManager.removeItem(atPath: item.containerPath) } catch { continue }
                }
                ids.append(item.id)
                removed.append(item)
            }
            removeFromManifest(ids, root: root)
        }
        return removed
    }

    /// Purges whatever has been in the vault longer than `retention`.
    @discardableResult
    public func purgeExpired(retention: VaultRetention) -> [VaultItem] {
        guard let interval = retention.interval else { return [] }
        let cutoff = now().addingTimeInterval(-interval)
        return purge(items().filter { $0.deletedAt <= cutoff })
    }

    /// Purges everything.
    @discardableResult
    public func empty() -> [VaultItem] {
        purge(items())
    }

    // MARK: Helpers

    /// "name (restored).ext", then "name (restored 2).ext", … A leading dot isn't an extension.
    public static func restoredName(_ name: String, isTaken: (String) -> Bool) -> String {
        let base: String
        let ext: String
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            base = String(name[..<dot])
            ext = String(name[dot...])
        } else {
            base = name
            ext = ""
        }
        var attempt = 1
        while attempt < 10_000 {
            let candidate = base + (attempt == 1 ? " (restored)" : " (restored \(attempt))") + ext
            if !isTaken(candidate) { return candidate }
            attempt += 1
        }
        return base + " (restored \(UUID().uuidString))" + ext
    }

    /// Allocated bytes of a file, or of a folder and everything in it. Symlinks aren't followed.
    public static func measure(_ path: String) -> Int64 {
        let (status, info) = POSIX.lstatPath(path)
        guard status == 0 else { return 0 }
        var total = POSIX.allocatedBytes(info)
        guard POSIX.kind(of: info.st_mode) == .directory,
              case .success(let names) = POSIX.directoryEntryNames(path) else { return total }
        for name in names {
            let (sum, overflow) = total.addingReportingOverflow(measure(path + "/" + name))
            total = overflow ? Int64.max : sum
        }
        return total
    }

    private func prepare(_ root: String) throws {
        do {
            try fileManager.createDirectory(atPath: root + "/items", withIntermediateDirectories: true)
        } catch {
            throw VaultError.cannotCreateVault(root, error.localizedDescription)
        }
        // Keep Spotlight out of the vault.
        let marker = root + "/.metadata_never_index"
        if !fileManager.fileExists(atPath: marker) {
            _ = fileManager.createFile(atPath: marker, contents: Data())
        }
        #if os(macOS)
        var url = URL(fileURLWithPath: root, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #endif
    }

    /// Renames `source` to `destination` without overwriting an existing destination.
    /// Returns 0 on success, or an errno value on failure.
    private static func renameExclusive(from source: String, to destination: String) -> Int32 {
        #if os(macOS)
        if renamex_np(source, destination, UInt32(RENAME_EXCL)) == 0 {
            return 0
        }
        let code = POSIX.currentErrno
        if code != ENOTSUP && code != EINVAL {
            return code
        }
        #endif
        if POSIX.lstatPath(destination).status == 0 {
            return EEXIST
        }
        return rename(source, destination) == 0 ? 0 : POSIX.currentErrno
    }

    private func manifestPath(_ root: String) -> String { root + "/manifest.json" }

    private func loadManifest(_ root: String) throws -> Manifest {
        let path = manifestPath(root)
        guard POSIX.lstatPath(path).status == 0 else { return Manifest() }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw VaultError.manifest("Couldn't read \(path): \(error.localizedDescription)")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Manifest.self, from: data)
        } catch {
            let backup = backupCorruptManifest(data: data, root: root)
            if let backup {
                throw VaultError.manifest("Manifest at \(path) is corrupt (backed up to \(backup)): \(error.localizedDescription)")
            }
            throw VaultError.manifest("Manifest at \(path) is corrupt: \(error.localizedDescription)")
        }
    }

    /// Saves a copy of corrupt manifest bytes beside `manifest.json` unless an identical backup already exists.
    private func backupCorruptManifest(data: Data, root: String) -> String? {
        if let existing = try? fileManager.contentsOfDirectory(atPath: root) {
            for name in existing where name.hasPrefix("manifest.corrupt") && name.hasSuffix(".json") {
                if let saved = fileManager.contents(atPath: VaultLocator.join(root, name)), saved == data {
                    return name
                }
            }
        }
        var attempt = 1
        while attempt < 1000 {
            let name = attempt == 1 ? "manifest.corrupt.json" : "manifest.corrupt-(attempt).json"
            let path = VaultLocator.join(root, name)
            if POSIX.lstatPath(path).status != 0 {
                do {
                    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                    return name
                } catch {
                    return nil
                }
            }
            attempt += 1
        }
        return nil
    }

    private func saveManifest(_ manifest: Manifest, root: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try data.write(to: URL(fileURLWithPath: manifestPath(root)), options: .atomic)
    }

    /// Items in one vault, re-based onto where its volume is mounted now. Drops missing ones.
    private func loadItems(_ root: String) throws -> [VaultItem] {
        var manifest = try loadManifest(root)
        let volume = locator.volumeRoot(forVault: root)
        var kept: [VaultItem] = []
        var changed = false
        for var item in manifest.items {
            item.vaultRoot = root
            item.originalPath = VaultLocator.join(volume, item.volumeRelativePath)
            if POSIX.lstatPath(item.storedPath).status == 0 {
                kept.append(item)
            } else {
                changed = true
            }
        }
        if changed {
            manifest.items = manifest.items.filter { old in kept.contains { $0.id == old.id } }
            try? saveManifest(manifest, root: root)
        }
        return kept
    }

    private func removeFromManifest(_ ids: [UUID], root: String) {
        guard !ids.isEmpty, var manifest = try? loadManifest(root) else { return }
        let drop = Set(ids)
        manifest.items.removeAll { drop.contains($0.id) }
        try? saveManifest(manifest, root: root)
    }

    private func knownRoots() -> [String] {
        var roots = [locator.homeVaultRoot]
        if let data = fileManager.contents(atPath: registryURL.path),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            for root in saved where !roots.contains(root) { roots.append(root) }
        }
        if let entries = try? fileManager.contentsOfDirectory(atPath: volumesDirectory) {
            for entry in entries.sorted() {
                let candidate = VaultLocator.clean(
                    VaultLocator.join(VaultLocator.join(volumesDirectory, entry), VaultLocator.folderName)
                )
                guard !roots.contains(candidate) else { continue }
                let (status, info) = POSIX.lstatPath(candidate)
                if status == 0 && POSIX.kind(of: info.st_mode) == .directory {
                    roots.append(candidate)
                }
            }
        }
        return roots
    }

    private func register(_ root: String) {
        var roots = knownRoots()
        guard !roots.dropFirst().contains(root), root != locator.homeVaultRoot else { return }
        roots.append(root)
        do {
            try fileManager.createDirectory(at: registryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Array(roots.dropFirst())).write(to: registryURL, options: .atomic)
        } catch {
            // The home vault is always found; other volumes are found again next time one is used.
        }
    }
}

/// Builds the removal closure a `LocalTransferEndpoint` uses for each delete mode.
public enum LocalRemoval {
    /// `sizes` maps standardized paths to the size the scan showed, so the vault doesn't re-measure.
    public static func remover(mode: DeletionMode, vault: Vault?, batch: UUID,
                               sizes: [String: Int64] = [:]) -> (URL) throws -> Void {
        switch mode {
        case .vault:
            return { url in
                guard let vault else { throw VaultError.noVaultLocation(url.path) }
                try vault.moveToVault(url, size: sizes[VaultLocator.clean(url.path)], batch: batch)
            }
        case .trash:
            return { url in
                #if os(macOS)
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                #else
                try FileManager.default.removeItem(at: url)
                #endif
            }
        case .permanent:
            return { url in try FileManager.default.removeItem(at: url) }
        }
    }
}
