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
        if !dismissed && !model.fullDiskAccessGranted {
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
            Text("Pick a drive in the sidebar, or scan any folder, to see what's using space.")
                .foregroundStyle(.secondary)
            Button("Scan Folder…") {
                model.chooseFolderAndScan()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
