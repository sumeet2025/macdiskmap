import SwiftUI
import SpaceMapKit

/// Bottom status bar: scan totals, selected item, and a Full Disk Access reminder if needed.
struct StatusBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            if let root = model.root {
                Text("\(SizeFormatter.string(root.size(model.sizeMode))) in \(root.fileCount.formatted()) files, \(root.folderCount.formatted()) folders")
                if let result = model.result {
                    Text(String(format: "scanned in %.1f s", result.duration))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let node = model.selectedNode {
                Text(node.url.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Text(SizeFormatter.string(node.size(model.sizeMode)))
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

/// Shown while scanning.
struct ScanProgressOverlay: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Scanning \(model.scanRoot?.path ?? "")")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(model.progress.itemsScanned.formatted()) items · \(SizeFormatter.string(model.progress.allocatedBytes))")
                .monospacedDigit()
            Text(model.progress.currentPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 420)
            Button("Cancel") {
                model.cancelScan()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 12)
    }
}

/// Banner suggesting Full Disk Access when protected folders were unreadable.
struct FullDiskAccessBanner: View {
    @EnvironmentObject private var model: AppModel
    let permissionDeniedCount: Int
    @State private var dismissed = false

    var body: some View {
        if !dismissed && !model.fullDiskAccessGranted && !model.isShowingPhone {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.orange)
                Text(message)
                Spacer()
                Button("Open Privacy Settings") {
                    FullDiskAccess.openSettings()
                }
                Button {
                    model.refreshVolumes()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Check again")
                Button {
                    dismissed = true
                } label: {
                    Image(systemName: "xmark")
                }
                .help("Dismiss")
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.12))
        }
    }

    private var message: String {
        if permissionDeniedCount > 0 {
            return "\(permissionDeniedCount.formatted()) item\(permissionDeniedCount == 1 ? "" : "s") couldn't be read. Grant Full Disk Access to include protected folders."
        }
        return "Without Full Disk Access, some protected folders are left out of scans."
    }
}

/// Welcome screen before any scan.
struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 56))
                .foregroundStyle(SpaceMapPalette.color(at: 0))
            Text("SpaceMap")
                .font(.largeTitle.weight(.semibold))
            Text("Pick a drive or Android phone in the sidebar, or scan any folder, to see what's using space.")
                .foregroundStyle(.secondary)
            Button("Scan Folder…") {
                model.chooseFolderAndScan()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Thin progress strip shown while rescanning, above the previous results.
struct ScanProgressStrip: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Rescanning \(model.scanRoot?.path ?? "")")
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(model.progress.itemsScanned.formatted()) items · \(SizeFormatter.string(model.progress.allocatedBytes))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { model.cancelScan() }
                .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.10))
    }
}

/// Header above results: scanned total, the volume's used capacity, and when it was scanned.
struct ScanSummaryHeader: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            if let root = model.root {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Scanned total (\(model.sizeMode.title))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(SizeFormatter.string(root.size(model.sizeMode)))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
                if let volume = model.currentVolume, let used = volume.usedCapacity {
                    Divider().frame(height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(volume.name) used")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text(SizeFormatter.string(used))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                            if let total = volume.totalCapacity {
                                Text("of \(SizeFormatter.string(total))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if differsNoticeably(scanned: root.size(model.sizeMode), used: used) {
                        Label("Scanned total differs from the volume's used space", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("File Size counts the full length of sparse files (Docker.raw, VM disks) and APFS clones each time, and purgeable space or snapshots can make the volume's used figure differ. Size on Disk is closer to actual usage.")
                    }
                }
            }
            if let root = model.root, let storage = model.currentPhoneStorage {
                Divider().frame(height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(storage.displayName) used")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text(SizeFormatter.string(Int64(clamping: storage.usedBytes)))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text("of \(SizeFormatter.string(Int64(clamping: storage.maxCapacity)))")
                            .foregroundStyle(.secondary)
                    }
                }
                if Int64(clamping: storage.usedBytes) > root.size(model.sizeMode) {
                    Label("Apps and Android system files aren't visible over USB", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Android only shares user files (photos, downloads, documents, media) over File Transfer. App data, the OS and caches count toward used space but can't be listed, so the scanned total is usually smaller.")
                }
            }
            if model.sizeMode == .logical && !model.isShowingPhone {
                Label("File Size counts sparse files and APFS clones at full length", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Sparse files such as Docker.raw and VM disk images report their full length even when little is stored, and APFS clones are each counted in full. Switch to Size on Disk for a total closer to actual usage.")
            }
            Spacer()
            if let session = model.currentSession, let date = session.scannedAt {
                Text("Scanned \(date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(date.formatted(date: .abbreviated, time: .standard))
            }
            Button {
                model.rescan()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning || model.scanRoot == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// More than 10% and more than 1 GB apart.
    private func differsNoticeably(scanned: Int64, used: Int64) -> Bool {
        guard used > 0 else { return false }
        let diff = abs(scanned - used)
        return diff > 1_000_000_000 && Double(diff) / Double(used) > 0.10
    }
}
