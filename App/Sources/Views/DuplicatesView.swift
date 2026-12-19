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

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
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
                Text("Duplicates in \((store.rootName as NSString).lastPathComponent.isEmpty ? store.rootName : (store.rootName as NSString).lastPathComponent)")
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
            .disabled(!store.hasResults)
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
            if let notice = store.notice {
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
