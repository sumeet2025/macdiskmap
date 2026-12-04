import Foundation
import SwiftUI
import SpaceMapKit

enum ComparePhase: Equatable {
    case idle
    case comparing
    case finished
    case cancelled
    case failed(String)
}

enum CompareFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case differences = "Differences"
    case onlyInLeft = "Only in Left"
    case onlyInRight = "Only in Right"
    case changed = "Changed"
    case identical = "Identical"

    var id: String { rawValue }

    func includes(_ status: CompareStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .differences:
            return status.isDifference
        case .onlyInLeft:
            return status == .onlyInLeft
        case .onlyInRight:
            return status == .onlyInRight
        case .changed:
            return [.differentSize, .differentDate, .differentContent, .typeMismatch].contains(status)
        case .identical:
            return status == .identical || status == .folderIdentical
        }
    }
}

/// One comparison of two folders.
@MainActor
final class CompareSession: ObservableObject, Identifiable {
    let id = UUID()
    @Published var leftURL: URL
    @Published var rightURL: URL
    @Published var options = CompareOptions()

    @Published var phase: ComparePhase = .idle
    @Published var result: CompareResult?
    @Published var progress = CompareProgress()
    @Published var filter: CompareFilter = .differences
    @Published var selectedIDs: Set<String> = []

    /// Filtered tree for display. Rebuilt when the result or filter changes.
    @Published private(set) var displayRoots: [CompareNode] = []

    var task: Task<Void, Never>?
    var generation = 0

    init(left: URL, right: URL) {
        self.leftURL = left
        self.rightURL = right
    }

    var title: String {
        "\(leftURL.lastPathComponent) ⇄ \(rightURL.lastPathComponent)"
    }

    var isRunning: Bool { phase == .comparing }

    func rebuildDisplayTree() {
        guard let result else {
            displayRoots = []
            return
        }
        displayRoots = result.root.children.compactMap { Self.filteredCopy($0, filter: filter) }
    }

    /// Returns a copy of the subtree containing only rows that pass the filter (folders are kept
    /// when they or a descendant pass). Returns nil if nothing in the subtree passes.
    static func filteredCopy(_ node: CompareNode, filter: CompareFilter) -> CompareNode? {
        let keptChildren = node.children.compactMap { filteredCopy($0, filter: filter) }
        let selfPasses = filter.includes(node.status)
        // Folders that contain differences pass the "Differences" filter through their status already,
        // but a folder whose own status is "Identical" can still be dropped.
        guard selfPasses || !keptChildren.isEmpty else { return nil }
        let copy = CompareNode(
            relativePath: node.id,
            name: node.name,
            left: node.left,
            right: node.right,
            status: node.status
        )
        for child in keptChildren { copy.append(child: child) }
        return copy
    }

    func node(withID id: String) -> CompareNode? {
        func find(_ nodes: [CompareNode]) -> CompareNode? {
            for node in nodes {
                if node.id == id { return node }
                if id.hasPrefix(node.id + "/"), let found = find(node.children) { return found }
            }
            return nil
        }
        return find(displayRoots) ?? result.flatMap { find($0.root.children) }
    }

    var selectedNode: CompareNode? {
        guard let id = selectedIDs.first else { return nil }
        return node(withID: id)
    }
}
