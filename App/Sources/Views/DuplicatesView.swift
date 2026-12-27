import SwiftUI
import AppKit
import QuickLook
import QuickLookThumbnailing
import QuickLookUI
import MacDiskMapKit

/// Files with identical contents in the current scan, biggest waste first.
struct DuplicatesView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: DuplicatesStore

    @State private var previewURL: URL?
    @State private var previewItems: [URL] = []
    @State private var showingOptions = false
    /// Remembered between launches. The preview starts at the bottom.
    @AppStorage("duplicates.previewVisible") private var previewVisible = true
    @AppStorage("duplicates.previewOnTop") private var previewOnTop = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            optionsBar
            Divider()
            if let notice = store.notice, notice.contains("in this scan") {
                noticeBar(notice)
                Divider()
            }
            if store.resultsArePhotosOnly {
                photosOnlyBar
                Divider()
            }
            if store.resultsMissSmallerFiles && !store.isRunning {
                smallerFilesBar
                Divider()
            }
            content
            if store.hasResults && !store.groups.isEmpty {
                Divider()
                bottomBar
            }
        }
        .quickLookPreview($previewURL, in: previewItems)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Button {
                model.closeDuplicates()
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .help("Back to the scan of \(store.rootName)")

            VStack(alignment: .leading, spacing: 2) {
                Text("Duplicates in \(store.hasResults && !store.searchedScopeTitle.isEmpty ? store.searchedScopeTitle : store.scopeTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if store.hasResults {
                    Text("\(SizeFormatter.string(store.wastedBytes)) in duplicates")
                        .font(.system(size: 26, weight: .semibold))
                        .monospacedDigit()
                    Text("\(store.groups.count.formatted()) \(store.groups.count == 1 ? "group" : "groups") · \(store.groups.reduce(0) { $0 + $1.files.count }.formatted()) files · keeping one copy of each frees this much")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Duplicates")
                        .font(.system(size: 26, weight: .semibold))
                }
            }
            Spacer()
            Picker("Show", selection: $store.filter) {
                Text("All files").tag(DuplicateFinder.Filter.all)
                Text("Photos & videos").tag(DuplicateFinder.Filter.photosAndVideos)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            .disabled(store.isRunning)
            Button {
                model.rescanDuplicates()
            } label: {
                Label("Search Again", systemImage: "arrow.clockwise")
            }
            .disabled(store.isRunning)
            .help("Search this scan again. Rescan the folder first to pick up files changed since.")
        }
        .padding(16)
    }


    /// Scope, minimum size, exclusions and sort order. Scope and exclusions take effect on Search Again;
    /// minimum size filters the results straight away once a search is done, and sort order too.
    private var optionsBar: some View {
        HStack(spacing: 12) {
            Text("Search in:")
                .foregroundStyle(.secondary)
            scopeMenu
            Picker("Minimum size", selection: $store.minimumSize) {
                ForEach(DuplicateMinimumSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
            .fixedSize()
            .help("Files smaller than this are skipped. Smaller files rarely free useful space.")
            Button {
                showingOptions = true
            } label: {
                Label(store.exclusions.excludedCount == 3 ? "Options" : "Options (\(store.exclusions.excludedCount) of 3 exclusions)",
                      systemImage: "slider.horizontal.3")
            }
            .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                optionsPopover
            }
            .help("Choose which folders the search leaves out")
            Picker("Sort by", selection: $store.sortOrder) {
                ForEach(DuplicateSortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            .fixedSize()
            .help("Order the duplicate groups")
            Spacer(minLength: 0)
            if store.hasResults && !store.isRunning {
                Text("Scope and exclusions change on Search Again.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Toggle(isOn: $previewVisible) {
                Label("Preview", systemImage: "rectangle.split.2x1")
            }
            .toggleStyle(.button)
            .help(previewVisible ? "Hide the side-by-side preview" : "Show the side-by-side preview")
        }
        .disabled(store.isRunning)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var scopeMenu: some View {
        Menu {
            if let folder = store.currentFolder {
                Button("Current Folder (\(folder.name))") { store.choose(scope: .currentFolder) }
            }
            if store.homeFolder != nil {
                Button("Home (~)") { store.choose(scope: .home) }
            }
            Button("Whole Scan") { store.choose(scope: .wholeScan) }
            Divider()
            if !store.commonFolders.isEmpty {
                ForEach(store.commonFolders, id: \.id) { folder in
                    Button(folder.name) { store.choose(scope: .folders([folder.id])) }
                }
                Divider()
            }
            Button("Choose Folders…") { chooseFolders() }
        } label: {
            Text(store.scopeTitle)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .fixedSize()
        .help("Which folders to search for duplicates. Uses the scan already done, so nothing is scanned again.")
    }

    private var optionsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Leave out of the search")
                .font(.headline)
            Toggle("System and protected folders", isOn: $store.exclusions.systemAndProtected)
                .help("/System, /usr, /Library, /private, /Applications, other drives under /Volumes, ~/Library, and folders protected by the safety rules. Your home folder and /Users are always searched.")
            Toggle("App bundles and packages", isOn: $store.exclusions.appBundles)
                .help(".app, .framework, .bundle, .photoslibrary, .xcodeproj and similar packages")
            Toggle("Developer and cache folders", isOn: $store.exclusions.developerAndCaches)
                .help(".git, node_modules, DerivedData, .build, Caches and similar folders")
            Text("A folder you pick yourself is always searched. Changes apply the next time you search.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 320)
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Search"
        panel.message = "Choose folders inside the scan of \(store.rootName)."
        panel.directoryURL = URL(fileURLWithPath: store.rootName)
        if panel.runModal() == .OK {
            store.chooseFolders(panel.urls)
        }
    }

    private func noticeBar(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(text)
            Spacer()
            Button("OK") { store.notice = nil }
                .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var photosOnlyBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle")
                .foregroundStyle(.secondary)
            Text("These results only cover photos and videos, because that's what was searched.")
            Spacer()
            Button("Search All Files") {
                store.filter = .all
                model.rescanDuplicates()
            }
            .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var smallerFilesBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(.secondary)
            Text(store.searchedMinimumSize == 1
                 ? "Current results only include files of certain sizes."
                 : "Current results only include files of \(store.searchedMinimumSizeTitle) or larger.")
            Spacer()
            Button("Search Again") { model.rescanDuplicates() }
                .controlSize(.small)
                .help("Search again with the smaller minimum size")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    /// The stats strip and the list, with the preview pane below or above it.
    private var resultsWithPreview: some View {
        Group {
            if previewVisible {
                VSplitView {
                    if previewOnTop {
                        previewPane
                            .frame(minHeight: 180, idealHeight: 280)
                    }
                    listWithStats
                        .frame(minHeight: 140)
                    if !previewOnTop {
                        previewPane
                            .frame(minHeight: 180, idealHeight: 280)
                    }
                }
            } else {
                listWithStats
            }
        }
        .onAppear { focusFirstGroupIfNeeded() }
        .onChange(of: store.groups.map(\.id)) { _, _ in focusFirstGroupIfNeeded() }
    }

    private var previewPane: some View {
        DuplicatePreviewPane(store: store, onTop: $previewOnTop, hide: { previewVisible = false }, quickLook: quickLook)
    }

    private var listWithStats: some View {
        VStack(spacing: 0) {
            statsStrip
            Divider()
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(store.groups.prefix(500)) { group in
                        DuplicateGroupCard(group: group, store: store, quickLook: quickLook,
                                           focus: { file in store.focus(group, file: file) })
                    }
                    if store.groups.count > 500 {
                        Text("Showing the first 500 groups in this order.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
            }
        }
    }

    /// Clickable pills: "All (12 groups · 340 MB) | 64 pictures · 64 MB | 12 videos · 1.2 GB".
    /// Clicking a kind shows only that kind; clicking it again, or All, shows everything.
    private var statsStrip: some View {
        let stats = store.categoryStats
        let all = store.groupsBeforeCategory
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                CategoryPill(title: "All (\(all.count.formatted()) \(all.count == 1 ? "group" : "groups") · \(SizeFormatter.string(store.wastedBytesBeforeCategory)))",
                             active: store.categoryFilter == nil) {
                    store.categoryFilter = nil
                }
                .help("Show duplicates of every kind of file")
                ForEach(stats) { stat in
                    CategoryPill(title: stat.summary, active: store.categoryFilter == stat.category) {
                        store.toggleCategory(stat.category)
                    }
                    .help(store.categoryFilter == stat.category ? "Show every kind of file again" : "Show only \(stat.category.label(count: 2))")
                }
            }
            .font(.callout)
            .monospacedDigit()
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .help("Counts every copy in the duplicate groups. The size is the space freed by keeping one copy of each.")
    }

    /// Shows the first group in the preview until the user clicks one, and moves on if the
    /// previewed group is filtered out or deleted.
    private func focusFirstGroupIfNeeded() {
        if store.focusedGroup == nil, let first = store.groups.first {
            store.focus(first)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch store.phase {
        case .idle:
            VStack(spacing: 10) {
                Text("The search was stopped.")
                    .foregroundStyle(.secondary)
                Button("Search for Duplicates") { model.rescanDuplicates() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .running:
            DuplicateSearchProgress(store: store)
        case .finished:
            if store.groups.isEmpty && !store.groupsBeforeCategory.isEmpty {
                VStack(spacing: 0) {
                    statsStrip
                    Divider()
                    VStack(spacing: 10) {
                        Text("No duplicates of this kind in the current results.")
                            .foregroundStyle(.secondary)
                        Button("Show All Kinds") { store.categoryFilter = nil }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if store.groups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 34))
                        .foregroundStyle(.green)
                    Text(store.filter == .all ? "No duplicate files found" : "No duplicate photos or videos found")
                        .font(.title3)
                    Text("Only files with exactly the same contents count. Similar photos aren't matched yet.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultsWithPreview
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(DuplicateKeepRule.allCases) { rule in
                    Button(rule.title) {
                        store.autoSelect(rule: rule) { model.safety.classify($0).level == .protected }
                    }
                }
            } label: {
                Label("Select All Visible", systemImage: "checklist")
            }
            .fixedSize()
            .help("Pick every copy but one in each group that's shown. Protected files are never picked.")
            Button("Clear Selection") { store.clearVisibleSelection() }
                .disabled(store.visibleSelection.isEmpty)
            if let notice = store.notice, !notice.contains("in this scan") {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Text(store.visibleSelection.isEmpty
                 ? "Nothing selected"
                 : "\(store.visibleSelection.count.formatted()) \(store.visibleSelection.count == 1 ? "file" : "files") selected (\(SizeFormatter.string(store.selectedBytes)))")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button {
                model.beginDuplicateDeletion(store.visibleSelection)
            } label: {
                Label(store.visibleSelection.isEmpty
                      ? "Move to Vault…"
                      : "Move \(store.visibleSelection.count.formatted()) to Vault (\(SizeFormatter.string(store.selectedBytes)))…",
                      systemImage: "archivebox")
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.visibleSelection.isEmpty || model.browseDeletionRunning)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func quickLook(_ file: DuplicateFile, _ group: DuplicateGroup) {
        previewItems = group.files.map(\.url)
        previewURL = file.url
    }
}

/// The running duplicate search: a progress bar, the current step and counts, and a timer that
/// ticks every second with the elapsed time and an estimate of the time left in this step.
private struct DuplicateSearchProgress: View {
    @ObservedObject var store: DuplicatesStore

    var body: some View {
        TimelineView(.periodic(from: store.startedAt ?? Date(), by: 1)) { context in
            let progress = store.progress
            VStack(spacing: 12) {
                if let progress, progress.total > 0 {
                    ProgressView(value: progress.fraction)
                        .frame(width: 320)
                    Text(progress.title)
                        .foregroundStyle(.secondary)
                    if let counts = countsText(progress) {
                        Text(counts)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    ProgressView()
                    Text("Grouping files by size…")
                        .foregroundStyle(.secondary)
                }
                Text(timerText(progress, now: context.date))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("Searching in \(store.scopeTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Stop") { store.stop() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func countsText(_ progress: DuplicateProgress) -> String? {
        guard progress.phase != .grouping, progress.total > 0 else { return nil }
        var text = "\(progress.done.formatted()) of \(progress.total.formatted()) files"
        if progress.bytesTotal > 0 {
            text += " · \(SizeFormatter.string(progress.bytesDone)) of \(SizeFormatter.string(progress.bytesTotal)) read"
        }
        return text
    }

    private func timerText(_ progress: DuplicateProgress?, now: Date) -> String {
        var text = "Elapsed \(DuplicateTiming.elapsedString(store.elapsed(at: now)))"
        guard let progress, progress.phase != .grouping, progress.total > 0 else {
            return text + " · Estimating time left…"
        }
        if let left = progress.estimatedSecondsLeft(at: now) {
            text += " · \(DuplicateTiming.remainingString(left))"
        } else if progress.fraction < 1 {
            text += " · Estimating time left…"
        }
        return text
    }
}

/// One set of identical files: a thumbnail, the size, and each copy with a checkbox.
private struct DuplicateGroupCard: View {
    @EnvironmentObject private var model: AppModel
    let group: DuplicateGroup
    @ObservedObject var store: DuplicatesStore
    let quickLook: (DuplicateFile, DuplicateGroup) -> Void
    /// Called when the user clicks a copy, to show the group in the preview.
    let focus: (DuplicateFile?) -> Void

    private var isFocused: Bool { store.focusedGroupID == group.id }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let first = group.files.first {
                FileThumbnail(url: first.url, size: 64)
                    .onTapGesture(count: 2) { quickLook(first, group) }
                    .help("Double-click for Quick Look")
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(group.files.first?.name ?? "")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(group.files.count) copies · \(SizeFormatter.string(group.size)) each")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(SizeFormatter.string(group.wastedBytes)) extra")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                    GroupSelectionButton(group: group, store: store)
                }
                ForEach(group.files) { file in
                    DuplicateFileRow(file: file,
                                     selected: store.selected.contains(file.path),
                                     verdict: model.showsSafetyColours ? model.safety.classify(file.path) : nil,
                                     toggle: {
                                         focus(file)
                                         store.toggle(file, in: group)
                                     },
                                     quickLook: { quickLook(file, group) })
                        .simultaneousGesture(TapGesture().onEnded { focus(file) })
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .background(store.selectedCount(in: group) > 0 ? Color.accentColor.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: isFocused ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { focus(nil) }
    }
}

private struct DuplicateFileRow: View {
    let file: DuplicateFile
    let selected: Bool
    let verdict: SafetyVerdict?
    let toggle: () -> Void
    let quickLook: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { selected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(selected ? "This copy will be moved to the Vault" : "Pick this copy for removal")
            if let verdict {
                SafetyDot(verdict: verdict, size: 11, followsBadgeSize: false)
            }
            Text(file.folder)
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundStyle(selected ? Color.secondary : Color.primary)
                .strikethrough(selected, color: .secondary)
                .help(file.path)
            Spacer(minLength: 8)
            if let date = file.modificationDate {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(action: quickLook) {
                Image(systemName: "eye")
            }
            .buttonStyle(.borderless)
            .help("Quick Look")
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
        }
        .font(.callout)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Quick Look", action: quickLook)
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Divider()
            Button(selected ? "Keep This Copy" : "Pick for Removal", action: toggle)
        }
    }
}

/// A Finder-style thumbnail, or the file's icon while it loads or if there's none.
struct FileThumbnail: View {
    let url: URL
    var size: CGFloat = 64

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .task(id: url) {
            image = await FileThumbnail.load(url, size: size)
        }
    }

    private static func load(_ url: URL, size: CGFloat) async -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                                   scale: scale, representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            return nil
        }
        return representation.nsImage
    }
}

/// Side-by-side preview of the copies in the selected duplicate group. It sits below the list by
/// default, can move above it, can be resized by dragging the divider, and can be hidden.
private struct DuplicatePreviewPane: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: DuplicatesStore
    @Binding var onTop: Bool
    let hide: () -> Void
    let quickLook: (DuplicateFile, DuplicateGroup) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label("Preview", systemImage: "rectangle.split.2x1")
                .font(.callout.weight(.semibold))
            if let group = store.focusedGroup {
                Text("\(group.files.count) copies · \(SizeFormatter.string(group.size)) each · \(SizeFormatter.string(group.wastedBytes)) extra")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                GroupSelectionButton(group: group, store: store)
            }
            Spacer()
            Picker("Position", selection: $onTop) {
                Image(systemName: "rectangle.bottomhalf.inset.filled").tag(false)
                    .help("Show the preview at the bottom")
                Image(systemName: "rectangle.tophalf.inset.filled").tag(true)
                    .help("Show the preview at the top")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Show the preview below or above the list")
            Button(action: hide) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Hide the preview")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder
    private var content: some View {
        if let group = store.focusedGroup {
            GeometryReader { geo in
                let count = max(1, group.files.count)
                let spacing: CGFloat = 10
                let available = geo.size.width - 20 - spacing * CGFloat(min(count, 3) - 1)
                let cardWidth = count <= 3 ? max(180, available / CGFloat(count)) : max(220, (geo.size.width - 20) / 3)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: spacing) {
                        ForEach(group.files) { file in
                            DuplicatePreviewCard(file: file, group: group, store: store,
                                                 highlighted: file.path == store.focusedFilePath,
                                                 quickLook: { quickLook(file, group) })
                                .frame(width: cardWidth)
                        }
                    }
                    .padding(10)
                }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 28))
                    .foregroundStyle(.tertiary)
                Text("Click a file in the list to compare its copies side by side.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// One copy in the side-by-side preview: the file itself, its name, full path, size and date.
private struct DuplicatePreviewCard: View {
    @EnvironmentObject private var model: AppModel
    let file: DuplicateFile
    let group: DuplicateGroup
    @ObservedObject var store: DuplicatesStore
    let highlighted: Bool
    let quickLook: () -> Void

    private var selected: Bool { store.selected.contains(file.path) }
    private var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if exists {
                    FilePreviewView(url: file.url)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "questionmark.folder")
                            .font(.system(size: 28))
                            .foregroundStyle(.tertiary)
                        Text("This file is no longer here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            HStack(spacing: 6) {
                if model.showsSafetyColours {
                    SafetyDot(verdict: model.safety.classify(file.path), size: 11, followsBadgeSize: false)
                }
                Text(file.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(selected, color: .secondary)
                Spacer(minLength: 4)
                if highlighted {
                    Text("Clicked")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
            }
            Text(file.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(file.path)
            HStack(spacing: 8) {
                Text(SizeFormatter.string(file.size))
                    .monospacedDigit()
                if let date = file.modificationDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                }
                Spacer(minLength: 4)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Toggle(selected ? "Marked for removal" : "Keep", isOn: Binding(get: { selected }, set: { _ in
                    store.focus(group, file: file)
                    store.toggle(file, in: group)
                }))
                .toggleStyle(.checkbox)
                .help(selected ? "This copy will be moved to the Vault" : "Mark this copy for removal")
                Spacer(minLength: 4)
                Button(action: quickLook) {
                    Image(systemName: "eye")
                }
                .buttonStyle(.borderless)
                .help("Quick Look")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
            }
            .font(.caption)
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: highlighted ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { store.focus(group, file: file) }
    }
}

/// A Quick Look preview of one file, for images, videos, PDFs, text, documents and more.
private struct FilePreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .compact) else { return NSView() }
        preview.autostarts = true
        preview.shouldCloseWithWindow = false
        preview.previewItem = url as NSURL
        return preview
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let preview = nsView as? QLPreviewView else { return }
        if (preview.previewItem as? NSURL) as URL? != url {
            preview.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? QLPreviewView)?.close()
    }
}

/// A stats pill that filters the list by kind of file.
private struct CategoryPill: View {
    let title: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .fontWeight(active ? .semibold : .regular)
                .foregroundStyle(active ? Color.white : Color.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(active ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// "Select extras" for one group, or "2 marked · Clear" when some copies in it are marked.
private struct GroupSelectionButton: View {
    @EnvironmentObject private var model: AppModel
    let group: DuplicateGroup
    @ObservedObject var store: DuplicatesStore

    var body: some View {
        let marked = store.selectedCount(in: group)
        if marked > 0 {
            Button("\(marked) marked · Clear") { store.clearSelection(in: group) }
                .controlSize(.small)
                .help("Unmark every copy in this group")
        } else {
            Button("Select extras") {
                store.selectExtras(in: group) { model.safety.classify($0).level == .protected }
            }
            .controlSize(.small)
            .help("Mark every copy in this group except the one kept by \(store.keepRule.title.lowercased()). Protected files are never marked.")
        }
    }
}
