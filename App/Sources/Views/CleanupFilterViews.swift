import SwiftUI
import MacDiskMapKit

/// The Show menu in the toolbar, to the left of the Scan Folder icon: show everything, or only
/// safe-to-clean items, check-first items, duplicates, large files, or one cleanup category.
/// CleanupFilterEngineView keeps the filter result up to date.
struct CleanupFilterMenu: View {
    @ObservedObject var session: ScanSession

    private static let mainChoices: [CleanupFilter] = [.all, .safeToClean, .checkFirst, .category(.duplicates), .category(.largeFiles)]
    private static let categoryChoices: [CleanupCategory] = CleanupCategory.allCases.filter { $0 != .duplicates && $0 != .largeFiles }

    var body: some View {
        // A pull-down Menu opens below the toolbar pill. A pop-up Picker would line the
        // checked item up on top of the pill, so the list started above it.
        Menu {
            ForEach(Self.mainChoices, id: \.self) { choice in
                choiceButton(choice, title: choice.title)
            }
            Divider()
            Section("Categories") {
                ForEach(Self.categoryChoices) { category in
                    choiceButton(.category(category), title: category.title)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Show:")
                    .foregroundStyle(.secondary)
                Text(session.cleanupFilter.title)
            }
            .padding(.horizontal, 6)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Show only certain items in the tree and treemap. Nothing is changed or deleted.")
    }

    /// One filter choice, with a checkmark beside the one currently shown.
    private func choiceButton(_ choice: CleanupFilter, title: String) -> some View {
        Button {
            guard session.cleanupFilter != choice else { return }
            // Apply after the menu has closed, as the picker did.
            Task { @MainActor in
                session.cleanupFilter = choice
            }
        } label: {
            if session.cleanupFilter == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// Keeps the filter result for a scan up to date. It lives in the results view rather than in
/// the toolbar menu, so it keeps running even if the Show menu is hidden or moved to the
/// toolbar overflow.
struct CleanupFilterEngineView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: ScanSession
    let root: FileNode

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: taskID) { await recompute() }
    }

    private var duplicateStore: DuplicatesStore? {
        model.duplicates(forSessionKey: AppModel.key(for: session.url))
    }

    private var taskID: String {
        let store = duplicateStore
        let duplicates = store.map { "\($0.hasResults)-\($0.report.duplicateFileCount)-\($0.report.wastedBytes)" } ?? "none"
        return "\(session.url.path)|\(session.treeRevision)|\(model.sizeMode.rawValue)|\(session.cleanupFilter)|\(duplicates)"
    }

    private func recompute() async {
        let filter = session.cleanupFilter
        guard filter.isActive else {
            session.cleanupResult = nil
            session.cleanupFilterWorking = false
            return
        }
        var duplicatePaths: Set<String>?
        if let store = duplicateStore, store.hasResults {
            duplicatePaths = Set(store.report.groups.flatMap { $0.files.map(\.path) })
        }
        if filter == .category(.duplicates) && duplicatePaths == nil {
            session.cleanupResult = nil
            session.cleanupFilterWorking = false
            return
        }
        session.cleanupFilterWorking = true
        let classifier = model.safety
        let mode = model.sizeMode
        let root = self.root
        let flag = TransferCancel()
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                CleanupFilterEngine.apply(filter, to: root, classifier: classifier, mode: mode,
                                          duplicatePaths: duplicatePaths, isCancelled: { flag.isSet })
            }.value
        } onCancel: {
            flag.set()
        }
        guard !Task.isCancelled, let result, session.cleanupFilter == filter else { return }
        session.cleanupResult = result
        session.cleanupFilterWorking = false
        keepFocusAndSelectionVisible(result)
    }

    /// If the treemap shows a folder the filter hides, go up to the nearest folder it shows.
    /// Hidden selected items are deselected so ⌘⌫ can't delete something that isn't shown.
    private func keepFocusAndSelectionVisible(_ result: CleanupFilterResult) {
        if var focus = session.focus {
            while !result.isVisible(focus), let parent = focus.parent { focus = parent }
            if focus.id != session.focus?.id { session.focusID = focus.parent == nil ? nil : focus.id }
        }
        let kept = session.selectedIDs.filter { id in
            guard let node = root.node(withID: id) else { return false }
            return result.isVisible(node)
        }
        if kept != session.selectedIDs { session.selectedIDs = kept }
    }
}

/// A slim strip above the tree, shown only while a filter other than All is on. It says how many
/// items match and how much they add up to, and offers Show All.
struct CleanupFilterBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: ScanSession

    var body: some View {
        HStack(spacing: 10) {
            summary
            Spacer(minLength: 0)
            Button("Show All") { session.cleanupFilter = .all }
                .help("Show every item again")
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var duplicateStore: DuplicatesStore? {
        model.duplicates(forSessionKey: AppModel.key(for: session.url))
    }

    @ViewBuilder
    private var summary: some View {
        let filter = session.cleanupFilter
        if filter == .category(.duplicates), duplicateStore?.hasResults != true {
            if duplicateStore?.isRunning == true {
                ProgressView().controlSize(.small)
                if let store = duplicateStore {
                    TimelineView(.periodic(from: store.startedAt ?? Date(), by: 1)) { context in
                        Text(store.runningStatus(at: context.date))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    Text("Searching for duplicates…").foregroundStyle(.secondary)
                }
            } else {
                Text("Duplicates haven't been searched for in this scan yet.").foregroundStyle(.secondary)
                Button("Find Duplicates") { model.findDuplicatesInBackground() }
                    .help("Search this scan for files with identical contents")
            }
        } else if session.cleanupFilterWorking || session.cleanupResult == nil {
            ProgressView().controlSize(.small)
            Text("Filtering…").foregroundStyle(.secondary)
        } else if let result = session.cleanupResult {
            Text(summaryText(result))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .help(explanation(filter))
        }
    }

    private func summaryText(_ result: CleanupFilterResult) -> String {
        let size = SizeFormatter.string(result.totalBytes)
        let count = result.matchCount.formatted()
        let items = result.matchCount == 1 ? "item" : "items"
        switch result.filter {
        case .safeToClean:
            return "Safe to clean: \(count) \(items) · \(size)"
        case .checkFirst:
            return "Check first: \(count) \(items) · \(size)"
        case .category(.duplicates):
            return "Duplicates: \(count) \(items) · \(size), counting every copy"
        default:
            return "\(result.filter.title): \(count) \(items) · \(size)"
        }
    }

    private func explanation(_ filter: CleanupFilter) -> String {
        switch filter {
        case .category(.largeFiles):
            return "Files of at least 100 MB. Folders that hold them stay visible so you can reach them."
        case .category(.oldFiles):
            return "Files not changed in over a year. Folders that hold them stay visible so you can reach them."
        case .category(.downloads):
            return "Files in Downloads that are at least 100 MB or haven't changed in over a year."
        case .category(.duplicates):
            return "Every copy the duplicate finder found, including the one you'd keep."
        default:
            return "Folders that hold matching items stay visible so you can reach them. Items inside a match are shown too."
        }
    }
}

extension ScanSession {
    /// The filter result to apply to the tree and treemap, or nil to show everything.
    var activeCleanupFilter: CleanupFilterResult? {
        guard cleanupFilter.isActive, let result = cleanupResult, result.filter == cleanupFilter,
              !result.needsDuplicateSearch else { return nil }
        return result
    }
}
