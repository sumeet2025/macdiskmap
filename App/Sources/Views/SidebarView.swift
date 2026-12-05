import SwiftUI
import SpaceMapKit

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: deferredBinding($model.sidebarSelection)) {
            Section("Drives") {
                ForEach(model.volumes.filter { !$0.isDiskImage }) { volume in
                    HStack {
                        VolumeRow(volume: volume)
                        Spacer(minLength: 4)
                        ScanStateBadge(session: model.sessions[AppModel.key(for: volume.url)])
                    }
                    .tag(SidebarItem.volume(volume.url.path))
                }
            }
            AndroidSidebarSection(store: model.android)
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
                    }
                }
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
            HStack {
                Button {
                    model.chooseFolderAndScan()
                } label: {
                    Label("Scan Folder…", systemImage: "folder.badge.plus")
                }
                Button {
                    model.chooseFoldersToCompare()
                } label: {
                    Label("Compare…", systemImage: "arrow.left.arrow.right")
                }
                .help("Compare two folders, drives or phones (⇧⌘C)")
                Spacer()
                Button {
                    model.refreshVolumes()
                    model.android.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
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
            .buttonStyle(.borderless)
            .padding(8)
        }
        .onChange(of: model.sidebarSelection) { _, newValue in
            Task { @MainActor in
                model.sidebarSelectionChanged(newValue)
            }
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

/// Small indicator in the sidebar: scanning spinner, or a clock when a cached result is shown.
struct ScanStateBadge: View {
    let session: ScanSession?

    var body: some View {
        if let session {
            if session.isScanning {
                ProgressView()
                    .controlSize(.small)
                    .help("Scanning…")
            } else if let date = session.scannedAt {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .help("Scanned \(date.formatted(date: .abbreviated, time: .shortened))")
            }
        }
    }
}
