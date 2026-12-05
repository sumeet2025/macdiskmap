import Foundation

public enum TransferKind: String, Sendable, Hashable {
    case copy
    case move

    public var verb: String { self == .copy ? "Copy" : "Move" }
}

public enum TransferDirection: String, Sendable, Hashable {
    case leftToRight
    case rightToLeft

    public var reversed: TransferDirection { self == .leftToRight ? .rightToLeft : .leftToRight }
}

/// What to do with a file that exists on both sides with different contents.
public enum ConflictResolution: String, Sendable, Hashable, CaseIterable {
    /// Move the existing file to the Trash (a phone has none: it's deleted) and put the new one there.
    case replace
    /// Leave both files alone.
    case skip
    /// Keep the existing file and save the new one beside it as "name copy.ext".
    case keepBoth

    public var title: String {
        switch self {
        case .replace: return "Replace"
        case .skip: return "Skip"
        case .keepBoth: return "Keep Both"
        }
    }
}

/// One item on one side: where it is relative to the compared roots, its name and what the scan saw.
public struct TransferEntry: Sendable, Hashable {
    public let relativePath: String
    public let name: String
    public let side: CompareSide

    public init(relativePath: String, name: String, side: CompareSide) {
        self.relativePath = relativePath
        self.name = name
        self.side = side
    }
}

public struct TransferItem: Identifiable, Sendable, Hashable {
    public enum Action: Sendable, Hashable {
        /// Make a folder that only exists on the source side.
        case createFolder
        /// Copy a file across (and, for a move, remove the source once the copy is verified).
        case copyFile
        /// A move of a file the target already has, identical: only the source needs removing.
        case removeSourceOnly
    }

    public var id: String { source.relativePath }
    public var action: Action
    public var source: TransferEntry
    /// The item at the same path on the target side, if any.
    public var existing: TransferEntry?
    /// Both sides have the file and they differ: needs a Replace / Skip / Keep Both decision.
    public var isConflict: Bool

    /// Bytes a copy has to move.
    public var size: Int64 { action == .copyFile ? source.side.logicalSize : 0 }
}

/// Something selected that can't be transferred, with the reason to show the user.
public struct TransferBlocked: Identifiable, Sendable, Hashable {
    public var id: String { relativePath }
    public let relativePath: String
    public let reason: String
}

/// Everything a transfer will do, worked out from the comparison so the user can confirm it first.
public struct TransferPlan: Sendable {
    public var kind: TransferKind
    public var direction: TransferDirection
    /// In order: a folder is created before what goes in it.
    public var items: [TransferItem]
    public var blocked: [TransferBlocked]
    /// Folders that exist on the target, by relative path, with what the scan saw (their handles on a
    /// phone). "" is the compared root.
    public var targetFolders: [String: CompareSide]
    /// For a move: the source folders visited, deepest last, so empty ones can be removed afterwards.
    public var sourceFolders: [TransferEntry]
    /// Files that were already identical on both sides and so need no copy.
    public var identicalCount: Int

    public var conflicts: [TransferItem] { items.filter(\.isConflict) }
    public var copyItems: [TransferItem] { items.filter { $0.action == .copyFile } }
    public var fileCount: Int { copyItems.count }
    public var folderCount: Int { items.filter { $0.action == .createFolder }.count }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }
    public var isEmpty: Bool { items.isEmpty }
    public var removeOnlyCount: Int { items.filter { $0.action == .removeSourceOnly }.count }
}

/// Works out a `TransferPlan` from the selected rows of a comparison.
public enum TransferPlanner {
    /// `nodes` are the selected rows. Selecting a folder selects everything in it; selecting both a
    /// folder and something inside it counts the inside item once.
    public static func plan(nodes: [CompareNode], direction: TransferDirection, kind: TransferKind) -> TransferPlan {
        var plan = TransferPlan(kind: kind, direction: direction, items: [], blocked: [], targetFolders: [:],
                                sourceFolders: [], identicalCount: 0)

        func source(of node: CompareNode) -> CompareSide? { direction == .leftToRight ? node.left : node.right }
        func target(of node: CompareNode) -> CompareSide? { direction == .leftToRight ? node.right : node.left }
        func entry(_ node: CompareNode, _ side: CompareSide) -> TransferEntry {
            TransferEntry(relativePath: node.id, name: node.name, side: side)
        }

        let selectedIDs = Set(nodes.map(\.id))
        // Remember the target folders above each selected row: a phone needs their handles.
        for node in nodes {
            var ancestor = node.parent
            while let a = ancestor {
                if let t = target(of: a), t.kind == .directory { plan.targetFolders[a.id] = t }
                ancestor = a.parent
            }
        }

        // Picking a file inside a folder the target doesn't have yet: the folders above it come first.
        var madeFolders = Set<String>()
        func ensureAncestors(of node: CompareNode) {
            var chain: [CompareNode] = []
            var ancestor = node.parent
            while let a = ancestor {
                if !a.id.isEmpty { chain.append(a) }
                ancestor = a.parent
            }
            for a in chain.reversed() {
                guard let s = source(of: a), s.kind == .directory, target(of: a) == nil,
                      madeFolders.insert(a.id).inserted else { continue }
                plan.items.append(TransferItem(action: .createFolder, source: entry(a, s), existing: nil, isConflict: false))
            }
        }

        var visited = Set<String>()
        func visit(_ node: CompareNode) {
            guard visited.insert(node.id).inserted else { return }
            guard node.status != .ignored else { return }
            guard let s = source(of: node) else { return } // only on the other side: nothing to send
            let t = target(of: node)
            let sourceEntry = entry(node, s)

            switch s.kind {
            case .directory:
                if let t {
                    guard t.kind == .directory else {
                        plan.blocked.append(TransferBlocked(relativePath: node.id,
                                                            reason: "A folder here, but a file with the same name on the other side"))
                        return
                    }
                    plan.targetFolders[node.id] = t
                } else if !node.id.isEmpty {
                    if madeFolders.insert(node.id).inserted {
                        plan.items.append(TransferItem(action: .createFolder, source: sourceEntry, existing: nil, isConflict: false))
                    }
                }
                plan.sourceFolders.append(sourceEntry)
                for child in node.children { visit(child) }
            case .file:
                guard s.isReadable else {
                    plan.blocked.append(TransferBlocked(relativePath: node.id, reason: "Couldn't be read"))
                    return
                }
                guard let t else {
                    plan.items.append(TransferItem(action: .copyFile, source: sourceEntry, existing: nil, isConflict: false))
                    return
                }
                guard t.kind == .file else {
                    plan.blocked.append(TransferBlocked(relativePath: node.id,
                                                        reason: t.kind == .directory ? "A file here, but a folder with the same name on the other side"
                                                                                     : "Something that isn't a regular file is in the way on the other side"))
                    return
                }
                if node.status == .identical {
                    if kind == .move {
                        plan.items.append(TransferItem(action: .removeSourceOnly, source: sourceEntry,
                                                       existing: entry(node, t), isConflict: false))
                    } else {
                        plan.identicalCount += 1
                    }
                } else {
                    plan.items.append(TransferItem(action: .copyFile, source: sourceEntry,
                                                   existing: entry(node, t), isConflict: true))
                }
            case .symbolicLink, .other:
                plan.blocked.append(TransferBlocked(relativePath: node.id,
                                                    reason: s.kind == .symbolicLink ? "Symbolic links aren't transferred" : "Not a regular file or folder"))
            }
        }

        for node in nodes {
            // A row inside a selected folder is already covered by it.
            var covered = false
            var ancestor = node.parent
            while let a = ancestor {
                if selectedIDs.contains(a.id), !a.id.isEmpty { covered = true; break }
                ancestor = a.parent
            }
            if !covered {
                if source(of: node) != nil { ensureAncestors(of: node) }
                visit(node)
            }
        }
        return plan
    }
}

/// Names for "Keep Both": "photo.jpg" becomes "photo copy.jpg", then "photo copy 2.jpg".
public enum KeepBothNaming {
    public static func name(_ name: String, attempt: Int) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        let suffix = attempt <= 1 ? " copy" : " copy \(attempt)"
        return ext.isEmpty ? base + suffix : base + suffix + "." + ext
    }

    /// The first name from `name` onwards that `isTaken` doesn't claim.
    public static func firstFree(for name: String, isTaken: (String) throws -> Bool) rethrows -> String {
        var attempt = 1
        while attempt < 10_000 {
            let candidate = Self.name(name, attempt: attempt)
            if try !isTaken(candidate) { return candidate }
            attempt += 1
        }
        return name + " copy " + UUID().uuidString
    }
}

/// "a/b/c.txt" <-> ("a/b", "c.txt"). Relative paths use "/" and never start with one.
public enum RelativePath {
    public static func split(_ path: String) -> (parent: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }
}
