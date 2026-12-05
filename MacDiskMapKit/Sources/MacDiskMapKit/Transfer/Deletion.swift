import Foundation

/// One top-level item the user confirmed they want deleted (a folder includes everything in it).
public struct DeletionItem: Identifiable, Sendable, Hashable {
    public var id: String { entry.relativePath }
    public var entry: TransferEntry
    public var isPhone: Bool

    public init(entry: TransferEntry, isPhone: Bool) {
        self.entry = entry
        self.isPhone = isPhone
    }

    public var size: Int64 { entry.side.displaySize }
    public var isDirectory: Bool { entry.side.kind == .directory }
}

/// Everything a deletion will do, worked out before the confirmation sheet.
public struct DeletionPlan: Sendable {
    public var items: [DeletionItem]
    public var blocked: [TransferBlocked]

    public init(items: [DeletionItem] = [], blocked: [TransferBlocked] = []) {
        self.items = items
        self.blocked = blocked
    }

    public var fileCount: Int { items.filter { !$0.isDirectory }.count }
    public var folderCount: Int { items.filter(\.isDirectory).count }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }
    public var phoneCount: Int { items.filter(\.isPhone).count }
    public var macCount: Int { items.filter { !$0.isPhone }.count }
    public var isEmpty: Bool { items.isEmpty }
}

public enum DeletionPlanner {
    /// Browse mode: the selected file-tree nodes. Selecting a folder and something inside it
    /// counts the folder once.
    public static func plan(nodes: [FileNode], isPhone: Bool) -> DeletionPlan {
        let selected = Set(nodes.map(\.id))
        var plan = DeletionPlan()
        for node in nodes {
            var covered = false
            var ancestor = node.parent
            while let a = ancestor {
                if selected.contains(a.id) { covered = true; break }
                ancestor = a.parent
            }
            if covered { continue }
            let relative = relativePath(from: node)
            let side = FolderComparer.side(of: node)
            plan.items.append(DeletionItem(entry: TransferEntry(relativePath: relative, name: node.name, side: side),
                                           isPhone: isPhone))
        }
        return plan
    }

    /// Compare mode: the selected rows, taking only the left or only the right side.
    public static func plan(nodes: [CompareNode], takeLeft: Bool, isPhone: Bool) -> DeletionPlan {
        let selected = Set(nodes.map(\.id))
        var plan = DeletionPlan()
        for node in nodes {
            var covered = false
            var ancestor = node.parent
            while let a = ancestor {
                if selected.contains(a.id), !a.id.isEmpty { covered = true; break }
                ancestor = a.parent
            }
            if covered { continue }
            guard let side = takeLeft ? node.left : node.right else { continue }
            plan.items.append(DeletionItem(entry: TransferEntry(relativePath: node.id, name: node.name, side: side),
                                           isPhone: isPhone))
        }
        return plan
    }

    /// Path from the scan root down to `node`, "" for the root itself.
    public static func relativePath(from node: FileNode) -> String {
        let chain = node.pathFromRoot
        guard chain.count > 1 else { return "" }
        return chain.dropFirst().map(\.name).joined(separator: "/")
    }
}

public struct DeletionReport: Sendable, Equatable {
    public var removed = 0
    public var bytes: Int64 = 0
    public var failures: [TransferFailure] = []
    public var cancelled = false
    /// Relative paths that were actually removed, in the order they were, for patching the tree.
    public var removedPaths: [String] = []

    public init() {}

    public var succeeded: Bool { failures.isEmpty && !cancelled }
}

/// Deletes the confirmed items. A Mac item goes to the Trash; a phone item is permanently
/// removed with DeleteObject after the object is looked up and its size checked again.
public struct DeletionEngine {
    public let endpoint: TransferEndpoint

    public init(endpoint: TransferEndpoint) {
        self.endpoint = endpoint
    }

    public func run(plan: DeletionPlan, progress: ((TransferProgress) -> Void)? = nil,
                    isCancelled: () -> Bool = { false }) -> DeletionReport {
        var report = DeletionReport()
        var state = TransferProgress()
        state.filesTotal = plan.items.count
        state.bytesTotal = plan.totalBytes
        progress?(state)
        for item in plan.items {
            if isCancelled() { report.cancelled = true; break }
            state.currentPath = item.entry.relativePath
            progress?(state)
            do {
                try endpoint.remove(item.entry)
                report.removed += 1
                report.bytes += item.size
                report.removedPaths.append(item.entry.relativePath)
                state.filesDone += 1
                state.bytesDone += item.size
                progress?(state)
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                report.failures.append(TransferFailure(relativePath: item.entry.relativePath,
                                                       message: error.localizedDescription))
                if let mtp = error as? MTPError, mtp.breaksSession { break }
            }
        }
        return report
    }
}
