import Foundation
import SwiftUI
import AppKit
import MacDiskMapKit

/// Drives the Quick Look panel for the main window (`.quickLookPreview` in ContentView).
/// Only local files can be previewed; phone items are skipped. Used from the main thread only.
final class QuickLookController: ObservableObject {
    static let shared = QuickLookController()

    /// The item showing in the panel; nil closes it.
    @Published var url: URL?
    /// Everything that was selected, so the arrow keys in the panel move between them.
    @Published private(set) var items: [URL] = []

    var isShowing: Bool { url != nil }

    func show(_ urls: [URL]) {
        let local = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        guard let first = local.first else {
            NSSound.beep()
            return
        }
        items = local
        url = first
    }

    func toggle(_ urls: [URL]) {
        if isShowing {
            url = nil
        } else {
            show(urls)
        }
    }

    func close() { url = nil }
}

extension AppModel {
    /// Local files and folders selected in the current scan or comparison, in screen order where known.
    var quickLookCandidates: [URL] {
        if let comparison = currentComparison {
            return comparison.selectedNodes.compactMap { node in
                if let left = node.left, left.isLocal { return left.url }
                if let right = node.right, right.isLocal { return right.url }
                return nil
            }
        }
        guard let session = currentSession, let root = session.root else { return [] }
        return session.selectedIDs.sorted().compactMap { root.node(withID: $0)?.url }.filter(\.isFileURL)
    }

    var canQuickLook: Bool { !quickLookCandidates.isEmpty }

    /// Space or ⌘Y: show the selection, or close the panel if it's open.
    func toggleQuickLook() {
        QuickLookController.shared.toggle(quickLookCandidates)
    }

    /// From a right-click: the whole selection if the item is part of it, otherwise just the item.
    func quickLook(_ node: FileNode, selectedIDs: Set<String>) {
        if selectedIDs.contains(node.id), selectedIDs.count > 1, let root = currentSession?.root {
            var urls = [node.url]
            urls += selectedIDs.sorted().filter { $0 != node.id }.compactMap { root.node(withID: $0)?.url }
            QuickLookController.shared.show(urls)
        } else {
            QuickLookController.shared.show([node.url])
        }
    }
}
