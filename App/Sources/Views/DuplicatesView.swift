import SwiftUI
import AppKit
import QuickLook
import QuickLookThumbnailing
import MacDiskMapKit

/// Files with identical contents in the current scan, biggest waste first.
struct DuplicatesView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: DuplicatesStore

    @State private var previewURL: URL?
    @State private var previewItems: [URL] = []
    @State private var showingOptions = false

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


    /// Scope, minimum size and exclusions. Changing them takes effect on Search Again.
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
            Spacer(minLength: 0)
            if store.hasResults && !store.isRunning {
                Text("Change these, then click Search Again.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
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
                .help("/System, /usr, /Library, /private, /Applications, /Volumes, ~/Library, and folders protected by the safety rules. Your home folder and /Users are always searched.")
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
            if store.groups.isEmpty {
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
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.groups.prefix(500)) { group in
                            DuplicateGroupCard(group: group, store: store, quickLook: quickLook)
                        }
                        if store.groups.count > 500 {
                            Text("Showing the 500 groups that waste the most space.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                }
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
                Label("Select Duplicates", systemImage: "checklist")
            }
            .fixedSize()
            .help("Pick every copy but one in each group. Protected files are never picked.")
            Button("Clear") { store.selected = [] }
                .disabled(store.selected.isEmpty)
            if let notice = store.notice, !notice.contains("in this scan") {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Text(store.selected.isEmpty
                 ? "Nothing selected"
                 : "\(store.selected.count.formatted()) selected · \(SizeFormatter.string(store.selectedBytes))")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button {
                model.beginDuplicateDeletion(store.selected)
            } label: {
                Label("Move to Vault…", systemImage: "archivebox")
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.selected.isEmpty || model.browseDeletionRunning)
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
                }
                ForEach(group.files) { file in
                    DuplicateFileRow(file: file,
                                     selected: store.selected.contains(file.path),
                                     verdict: model.showsSafetyColours ? model.safety.classify(file.path) : nil,
                                     toggle: { store.toggle(file, in: group) },
                                     quickLook: { quickLook(file, group) })
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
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
