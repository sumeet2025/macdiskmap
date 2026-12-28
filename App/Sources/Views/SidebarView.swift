import SwiftUI
import MacDiskMapKit

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GeometryReader { geo in
            List(selection: deferredBinding($model.sidebarSelection)) {
            Section("Drives") {
                ForEach(model.volumes.filter { !$0.isDiskImage }) { volume in
                    HStack {
                        VolumeRow(volume: volume)
                        Spacer(minLength: 4)
                        ScanStateBadge(session: model.sessions[AppModel.key(for: volume.url)])
                    }
                    .tag(SidebarItem.volume(volume.url.path))
                    .contextMenu {
                        SidebarFolderActions(url: volume.url)
                    }
                }
            }
            AndroidSidebarSection(store: model.android)
            IOSSidebarSection(store: model.ios)
            if !model.chosenFolders.isEmpty {
                Section("Folders") {
                    ForEach(model.chosenFolders, id: \.path) { folder in
                        HStack {
                            Label {
                                Text(folder.lastPathComponent)
                            } icon: {
                                Image(systemName: "folder")
                            }
                            .help(folder.path)
                            Spacer(minLength: 0)
                            ScanStateBadge(session: model.sessions[AppModel.key(for: folder)])
                        }
                        .tag(SidebarItem.folder(folder.standardizedFileURL.path))
                        .contextMenu {
                            SidebarFolderActions(url: folder)
                            Divider()
                            Button("Remove from Sidebar") { model.removeChosenFolder(folder) }
                        }
                    }
                }
            }
            if model.showDiskImages && !model.diskImageVolumes.isEmpty {
                Section("Disk Images") {
                    ForEach(model.diskImageVolumes) { volume in
                        HStack {
                            Label {
                                Text(volume.name)
                                    .lineLimit(1)
                            } icon: {
                                Image(systemName: "opticaldiscdrive")
                            }
                            .help(volume.url.path)
                            Spacer(minLength: 0)
                            ScanStateBadge(session: model.sessions[AppModel.key(for: volume.url)])
                        }
                        .tag(SidebarItem.volume(volume.url.path))
                        .contextMenu {
                            SidebarFolderActions(url: volume.url)
                        }
                    }
                }
            }
            Section("Vault") {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Vault")
                            Text(model.vault.items.isEmpty
                                 ? "Deleted items wait here"
                                 : "\(model.vault.items.count.formatted()) \(model.vault.items.count == 1 ? "item" : "items") · \(SizeFormatter.string(model.vault.totalBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "archivebox")
                    }
                    Spacer(minLength: 0)
                }
                .tag(SidebarItem.vault)
                .help("Deleted items stay here for \(model.vault.retention == .never ? "as long as you like" : model.vault.retention.title) so you can put them back")
            }
            if !model.comparisonOrder.isEmpty {
                Section("Comparisons") {
                    ForEach(model.comparisonOrder, id: \.self) { id in
                        if let comparison = model.comparisons[id] {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(comparison.title)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if comparison.isRunning {
                                        Text("Comparing…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else if let result = comparison.result {
                                        Text("\(result.summary.differenceCount.formatted()) differences")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: "arrow.left.arrow.right")
                            }
                            .tag(SidebarItem.compare(id))
                            .contextMenu {
                                Button("Remove Comparison") { model.removeComparison(id) }
                            }
                        }
                    }
                }
            }
        }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                SidebarBottomChrome(sidebarHeight: geo.size.height)
            }
            .onChange(of: model.sidebarSelection) { _, newValue in
                Task { @MainActor in
                    model.sidebarSelectionChanged(newValue)
                }
            }
        }
    }
}

// MARK: - Credits card

/// Buttons always stay visible. The credits card sits above them when the sidebar is tall
/// enough; otherwise it collapses to a version line, or hides, so the device list stays usable.
private struct SidebarBottomChrome: View {
    let sidebarHeight: CGFloat
    @EnvironmentObject private var model: AppModel
    @State private var buttonsHeight: CGFloat = 120
    @State private var fullCardHeight: CGFloat = 220
    @State private var compactCardHeight: CGFloat = 48

    /// Keeps a usable stretch of the drive and phone list visible.
    private let minListHeight: CGFloat = 220
    private let chromePadding: CGFloat = 20
    private let stackSpacing: CGFloat = 8

    var body: some View {
        let room = sidebarHeight - buttonsHeight - chromePadding - stackSpacing - minListHeight
        VStack(spacing: stackSpacing) {
            if room >= fullCardHeight {
                SidebarCreditsCard(style: .full)
                    .background(HeightReader(height: $fullCardHeight))
            } else if room >= compactCardHeight {
                SidebarCreditsCard(style: .compact)
                    .background(HeightReader(height: $compactCardHeight))
            }

            buttonBlock
                .background(HeightReader(height: $buttonsHeight))
        }
        .padding(10)
    }

    private var buttonBlock: some View {
        VStack(spacing: 8) {
            Button {
                model.chooseFolderAndScan()
            } label: {
                Label("Scan Folder…", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("Scan a folder (⌘O)")

            Button {
                model.chooseFoldersToCompare()
            } label: {
                Label("Compare Folders…", systemImage: "arrow.left.arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .help("Compare two folders, drives or phones (⇧⌘C)")

            Button {
                model.showDuplicates()
            } label: {
                Label("Duplicate Finder", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!model.canFindDuplicates)
            .help("Find files with identical contents in this scan (⇧⌘D)")

            HStack {
                Spacer()
                Button {
                    model.refreshVolumes()
                    model.android.refresh()
                    model.ios.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh drives and phones")
                Menu {
                    Toggle("Show Disk Images", isOn: $model.showDiskImages)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Sidebar options")
            }
        }
    }
}

private struct HeightReader: View {
    @Binding var height: CGFloat

    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(key: ViewHeightKey.self, value: geo.size.height)
        }
        .onPreferenceChange(ViewHeightKey.self) { value in
            if abs(value - height) > 1 {
                height = value
            }
        }
    }
}

private struct ViewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SidebarCreditsCard: View {
    enum Style { case full, compact }

    let style: Style
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if style == .full {
                fullCard
            } else {
                compactCard
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08))
                }
        }
        .accessibilityElement(children: .contain)
    }

    private var compactCard: some View {
        Button(action: openAbout) {
            HStack(spacing: 6) {
                Text("MacDiskMap")
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(.secondary)
                Text("Version \(AboutInfo.versionString)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.caption)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("About MacDiskMap")
    }

    private var fullCard: some View {
        VStack(spacing: 8) {
            Button(action: openAbout) {
                VStack(spacing: 2) {
                    Text("MacDiskMap")
                        .font(.subheadline.weight(.semibold))
                    Text("Version \(AboutInfo.versionString)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Made by \(AboutInfo.authorFirstName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("About MacDiskMap")

            Button(action: openPrimal) {
                VStack(spacing: 6) {
                    QRCodeView(content: AboutInfo.primalURL, size: 84)
                    Text("Follow on Nostr")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Follow on Nostr — \(AboutInfo.primalDisplay)")
            .accessibilityLabel("Follow on Nostr")

            if let url = URL(string: AboutInfo.xURL) {
                Link(destination: url) {
                    Text("X: \(AboutInfo.xHandle)")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Open \(AboutInfo.xHandle) on X")
                .accessibilityLabel("X: \(AboutInfo.xHandle)")
            }
        }
    }

    private func openAbout() {
        openWindow(id: AboutWindow.id)
    }

    private func openPrimal() {
        if let url = URL(string: AboutInfo.primalURL) {
            openURL(url)
        }
    }
}

struct VolumeRow: View {
    let volume: VolumeInfo

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: volume.symbolName)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(volume.name)
                    .lineLimit(1)
                if let fraction = volume.usedFraction, let used = volume.usedCapacity, let total = volume.totalCapacity {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(fraction > 0.9 ? .red : .accentColor)
                    Text("\(SizeFormatter.string(used)) used of \(SizeFormatter.string(total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .help(volume.url.path)
    }
}

/// Small indicator in the sidebar: a spinner only while that item is being scanned, then a checkmark.
/// Observes the session directly so the badge doesn't stay on "scanning" after the scan finishes
/// (a List row that only reads the session through AppModel can miss the change).
struct ScanStateBadge: View {
    let session: ScanSession?

    var body: some View {
        if let session {
            LiveScanBadge(session: session)
        }
    }
}

private struct LiveScanBadge: View {
    @ObservedObject var session: ScanSession

    var body: some View {
        Group {
            if session.isScanning {
                ProgressView()
                    .controlSize(.small)
                    .help("Scanning…")
            } else if session.scannedAt != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .help(session.scannedAt.map { "Scanned \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Scanned")
            }
        }
        // ProgressView in a List can keep spinning if the view identity doesn't change when it stops.
        .id("\(session.id)-\(session.phase)-\(session.generation)-\(session.scannedAt?.timeIntervalSince1970 ?? 0)")
    }
}

/// Folder actions for a drive or a folder in the sidebar.
struct SidebarFolderActions: View {
    @EnvironmentObject private var model: AppModel
    let url: URL

    var body: some View {
        Button("Compare This Folder…") { model.compareFolder(url) }
        Button("Find Duplicates in This Folder") { model.findDuplicates(inSidebarFolder: url) }
        Button("Scan This Folder") { model.scanFolder(url) }
    }
}
