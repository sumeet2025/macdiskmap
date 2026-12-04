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

extension AppModel {
    /// Asks for two folders and starts a comparison.
    func chooseFoldersToCompare() {
        guard let left = pickFolder(message: "Choose the LEFT folder to compare") else { return }
        guard let right = pickFolder(message: "Choose the RIGHT folder to compare") else { return }
        startComparison(left: left, right: right)
    }

    private func pickFolder(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = message
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func startComparison(left: URL, right: URL) {
        let session = CompareSession(left: left, right: right)
        comparisons[session.id] = session
        comparisonOrder.append(session.id)
        observe(session)
        sidebarSelection = .compare(session.id)
        detailMode = .compare(session.id)
        runComparison(session)
    }

    var currentComparison: CompareSession? {
        if case .compare(let id) = detailMode { return comparisons[id] }
        return nil
    }

    func runComparison(_ session: CompareSession) {
        session.task?.cancel()
        session.generation += 1
        let generation = session.generation
        session.phase = .comparing
        session.progress = CompareProgress()
        let left = session.leftURL
        let right = session.rightURL
        let options = session.options

        session.task = Task { [weak session] in
            do {
                let result = try await FolderComparer().compare(left: left, right: right, options: options) { progress in
                    Task { @MainActor [weak session] in
                        guard let session, session.generation == generation, session.phase == .comparing else { return }
                        session.progress = progress
                    }
                }
                guard let session, session.generation == generation else { return }
                session.result = result
                session.phase = .finished
                session.rebuildDisplayTree()
            } catch is CancellationError {
                guard let session, session.generation == generation else { return }
                session.phase = session.result == nil ? .cancelled : .finished
            } catch {
                guard let session, session.generation == generation else { return }
                session.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelComparison(_ session: CompareSession) {
        session.task?.cancel()
    }

    func removeComparison(_ id: UUID) {
        comparisons[id]?.task?.cancel()
        comparisons[id] = nil
        comparisonOrder.removeAll { $0 == id }
        comparisonObservers[id] = nil
        if sidebarSelection == .compare(id) {
            sidebarSelection = nil
            detailMode = .browse
        }
    }

    func swapComparisonSides(_ session: CompareSession) {
        swap(&session.leftURL, &session.rightURL)
        runComparison(session)
    }
}
