import SwiftUI
import AppKit
import MacDiskMapKit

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
            HStack(spacing: 6) {
                Text("\(model.progress.itemsScanned.formatted()) items · \(SizeFormatter.string(model.progress.allocatedBytes))")
                if let startedAt = model.scanStartedAt {
                    Text("·")
                        .foregroundStyle(.secondary)
                    ScanElapsedText(startedAt: startedAt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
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
        if !dismissed && !model.fullDiskAccessGranted && !model.isShowingPhone && !model.isShowingIOS {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.orange)
                    if permissionDeniedCount > 0 {
                        Button {
                            model.showingUnreadablePaths = true
                        } label: {
                            Text("\(permissionDeniedCount.formatted()) \(permissionDeniedCount == 1 ? "item" : "items") couldn't be read")
                                .underline()
                        }
                        .buttonStyle(.plain)
                        .help("Show the paths that couldn't be read")
                        Text("Grant Full Disk Access to include protected folders.")
                    } else {
                        Text("Without Full Disk Access, some protected folders are left out of scans.")
                    }
                    Spacer()
                    Button("Open Privacy Settings") {
                        FullDiskAccess.openSettings()
                    }
                    Button("Show App in Finder") {
                        model.revealAppInFinder()
                    }
                    .help("Drag the app into the Full Disk Access list, then relaunch")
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
                Text("Drag the app into the Full Disk Access list, then relaunch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.12))
        }
    }
}

/// The capped list of paths the last scan couldn't read.
struct UnreadablePathsSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let paths = model.result?.unreadablePaths ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Couldn't be read")
                .font(.title3.weight(.semibold))
            Text("These are the paths MacDiskMap couldn't read. Grant the app Full Disk Access, then rescan, to include protected folders.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(paths, id: \.self) { path in
                        Text(path)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 280)
            HStack {
                Spacer()
                Button("OK") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

/// Welcome screen before any scan.
struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 56))
                .foregroundStyle(MacDiskMapPalette.color(at: 0))
            Text("MacDiskMap")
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

/// "Elapsed 0:14" (or "Elapsed 1:05:12"), refreshed once a second while a scan runs.
struct ScanElapsedText: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text("Elapsed \(ScanElapsedFormatter.string(context.date.timeIntervalSince(startedAt)))")
                .monospacedDigit()
        }
    }
}

/// Formats an elapsed time as m:ss, or h:mm:ss once it passes an hour.
enum ScanElapsedFormatter {
    static func string(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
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
            if let startedAt = model.scanStartedAt {
                ScanElapsedText(startedAt: startedAt)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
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

/// Confirmation before a delete. Mac items go to the Vault unless another option is picked under
/// More Options; phone items are deleted for good. Nothing is removed until this is confirmed.
struct DeletionConfirmationSheet: View {
    let plan: DeletionPlan
    let sourceName: String
    @Binding var mode: DeletionMode
    var retention: VaultRetention = .standard
    /// Safety verdicts by item ID, for Mac items.
    var verdicts: [String: SafetyVerdict] = [:]
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var showsOptions = false
    @State private var confirmingPermanent = false
    @State private var acknowledgedProtected = false

    private var risky: [(name: String, verdict: SafetyVerdict)] {
        plan.items.compactMap { item -> (name: String, verdict: SafetyVerdict)? in
            guard let verdict = verdicts[item.id], verdict.level == .protected || verdict.level == .checkFirst else { return nil }
            return (item.entry.relativePath.isEmpty ? item.entry.name : item.entry.relativePath, verdict)
        }
        .sorted { $0.verdict.level > $1.verdict.level }
    }

    private var needsAcknowledgement: Bool {
        verdicts.values.contains { $0.level == .protected } && !acknowledgedProtected
    }

    var body: some View {
        let phone = plan.phoneCount > 0 && plan.macCount == 0
        let mixed = plan.phoneCount > 0 && plan.macCount > 0
        VStack(alignment: .leading, spacing: 12) {
            Text(title(phone: phone))
                .font(.title3.weight(.semibold))
            Text("From “\(sourceName)”.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                if plan.fileCount > 0 {
                    Text("\(plan.fileCount.formatted()) \(plan.fileCount == 1 ? "file" : "files") · \(SizeFormatter.string(plan.totalBytes))")
                        .fontWeight(.medium)
                }
                if plan.folderCount > 0 {
                    Text("\(plan.folderCount.formatted()) \(plan.folderCount == 1 ? "folder" : "folders"), including everything in them")
                }
            }
            if phone || mixed {
                Label(phone
                      ? "A phone has no Trash or Vault. This permanently deletes the items and can't be undone."
                      : "Items on the phone will be permanently deleted (a phone has no Trash). Items on the Mac go to the Vault.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                modeExplanation
                DisclosureGroup("More options", isExpanded: $showsOptions) {
                    Picker("Delete by", selection: $mode) {
                        Text("Move to the Vault (can be undone)").tag(DeletionMode.vault)
                        Text("Move to the Trash").tag(DeletionMode.trash)
                        Text("Delete immediately (can't be undone)").tag(DeletionMode.permanent)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .padding(.top, 4)
                }
            }
            if !risky.isEmpty {
                DeletionSafetySummary(risky: risky, acknowledged: $acknowledgedProtected)
            }
            DisclosureGroup("Items (\(plan.items.count.formatted()))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(plan.items.prefix(200)) { item in
                            HStack {
                                Image(systemName: item.isDirectory ? "folder" : "doc")
                                    .foregroundStyle(.secondary)
                                if let verdict = verdicts[item.id] {
                                    SafetyDot(verdict: verdict, size: 11, followsBadgeSize: false)
                                }
                                Text(item.entry.relativePath.isEmpty ? item.entry.name : item.entry.relativePath)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(SizeFormatter.string(item.size))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .font(.caption)
                        }
                    }
                }
                .frame(height: 120)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                if !phone && mode == .permanent {
                    Button("Delete Immediately…") { confirmingPermanent = true }
                        .tint(.red)
                        .keyboardShortcut(.defaultAction)
                        .disabled(needsAcknowledgement)
                } else {
                    Button(confirmLabel(phone: phone), action: onConfirm)
                        .keyboardShortcut(.defaultAction)
                        .disabled(needsAcknowledgement)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .alert("Delete \(countLabel) permanently?", isPresented: $confirmingPermanent) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Immediately", role: .destructive, action: onConfirm)
        } message: {
            Text("They skip the Vault and the Trash, so they can't be put back.")
        }
    }

    @ViewBuilder
    private var modeExplanation: some View {
        switch mode {
        case .vault:
            Text(retention == .never
                 ? "You can put them back from the Vault in the sidebar until you empty it."
                 : "You can put them back from the Vault in the sidebar for \(retention.title). After that they're deleted for good.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .trash:
            Text("You can restore them from the Trash later.")
                .foregroundStyle(.secondary)
        case .permanent:
            Label("They'll be deleted right away and can't be put back.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    private func title(phone: Bool) -> String {
        if phone { return "Delete \(countLabel) from the phone?" }
        switch mode {
        case .vault: return "Move \(countLabel) to the Vault?"
        case .trash: return "Move \(countLabel) to the Trash?"
        case .permanent: return "Delete \(countLabel) immediately?"
        }
    }

    private func confirmLabel(phone: Bool) -> String {
        if phone { return "Delete" }
        return mode == .trash ? "Move to Trash" : "Move to Vault"
    }

    private var countLabel: String {
        let n = plan.items.count
        return "\(n.formatted()) \(n == 1 ? "item" : "items")"
    }
}
