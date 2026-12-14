import SwiftUI
import AppKit
import MacDiskMapKit

/// Deleted Mac items waiting to be purged: put them back, delete them now, or change how long
/// they're kept.
struct VaultView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: VaultStore

    @State private var selection: Set<UUID> = []
    @State private var confirmingEmpty = false
    @State private var confirmingDelete: [VaultItem] = []
    @State private var conflicted: [VaultItem] = []

    var body: some View {
        VStack(spacing: 0) {
            VaultHeader(store: store)
            Divider()
            if let notice = store.notice {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(notice)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") { store.notice = nil }
                        .buttonStyle(.borderless)
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.1))
                Divider()
            }
            if store.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text("The Vault is empty")
                        .font(.title3)
                    Text("When you delete something on your Mac, it waits here first, so you can put it back if you change your mind.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.items, selection: $selection) { item in
                    VaultRow(item: item, daysLeft: store.daysLeft(item), retention: store.retention)
                        .tag(item.id)
                        .contextMenu {
                            Button("Put Back") { restore(menuTargets(item)) }
                            Button("Show Original Folder in Finder") { revealOriginalFolder(item) }
                            Divider()
                            Button("Delete Now…") { confirmingDelete = menuTargets(item) }
                        }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            Divider()
            bottomBar
        }
        .onAppear { store.refresh() }
        .alert("Empty the Vault?", isPresented: $confirmingEmpty) {
            Button("Cancel", role: .cancel) {}
            Button("Empty Vault", role: .destructive) {
                store.empty()
                selection = []
            }
        } message: {
            Text("\(store.items.count.formatted()) \(store.items.count == 1 ? "item" : "items") (\(SizeFormatter.string(store.totalBytes))) will be deleted for good.")
        }
        .alert("Delete \(confirmingDelete.count.formatted()) \(confirmingDelete.count == 1 ? "item" : "items") now?",
               isPresented: Binding(get: { !confirmingDelete.isEmpty }, set: { if !$0 { confirmingDelete = [] } })) {
            Button("Cancel", role: .cancel) { confirmingDelete = [] }
            Button("Delete Now", role: .destructive) {
                let items = confirmingDelete
                confirmingDelete = []
                store.deleteNow(items)
                selection.subtract(items.map(\.id))
            }
        } message: {
            Text("They'll be deleted for good and can't be put back.")
        }
        .alert("Something new is in the way",
               isPresented: Binding(get: { !conflicted.isEmpty }, set: { if !$0 { conflicted = [] } })) {
            Button("Cancel", role: .cancel) { conflicted = [] }
            Button("Put Back as Copies") {
                let items = conflicted
                conflicted = []
                model.restoreFromVault(items, keepBoth: true)
                selection.subtract(items.map(\.id))
            }
        } message: {
            Text(conflictMessage)
        }
    }

    private var selectedItems: [VaultItem] {
        store.items.filter { selection.contains($0.id) }
    }

    /// Right-clicking a selected row acts on the whole selection; otherwise on that row.
    private func menuTargets(_ item: VaultItem) -> [VaultItem] {
        selection.contains(item.id) ? selectedItems : [item]
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Text(selection.isEmpty
                 ? "\(store.items.count.formatted()) \(store.items.count == 1 ? "item" : "items")"
                 : "\(selection.count.formatted()) selected · \(SizeFormatter.string(selectedItems.reduce(0) { $0 + $1.size }))")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("Empty Vault…") { confirmingEmpty = true }
                .disabled(store.items.isEmpty)
            Button("Delete Now…") { confirmingDelete = selectedItems }
                .disabled(selection.isEmpty)
            Button {
                restore(selectedItems)
            } label: {
                Label("Put Back", systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.borderedProminent)
            .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var conflictMessage: String {
        if conflicted.count == 1, let item = conflicted.first {
            return "There's already something named “\(item.name)” where it came from. Put it back as “\(Vault.restoredName(item.name) { _ in false })”?"
        }
        return "\(conflicted.count.formatted()) items have something new where they came from. Put them back as renamed copies?"
    }

    private func restore(_ items: [VaultItem]) {
        guard !items.isEmpty else { return }
        let taken = items.filter { store.isTaken($0) }
        let free = items.filter { !store.isTaken($0) }
        if !free.isEmpty {
            model.restoreFromVault(free, keepBoth: false)
            selection.subtract(free.map(\.id))
        }
        if !taken.isEmpty {
            conflicted = taken
        }
    }

    private func revealOriginalFolder(_ item: VaultItem) {
        var folder = URL(fileURLWithPath: item.originalFolder, isDirectory: true)
        // The folder may be gone too; show the nearest one that's still there.
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" {
            folder.deleteLastPathComponent()
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}

/// Big total, item count, and how long items are kept.
private struct VaultHeader: View {
    @ObservedObject var store: VaultStore

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 30))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("In the Vault")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(SizeFormatter.string(store.totalBytes))
                    .font(.system(size: 28, weight: .semibold))
                    .monospacedDigit()
                Text(store.retention == .never
                     ? "\(store.items.count.formatted()) \(store.items.count == 1 ? "item" : "items") · kept until you empty the Vault"
                     : "\(store.items.count.formatted()) \(store.items.count == 1 ? "item" : "items") · each is deleted for good \(store.retention.title) after you delete it")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("Keep deleted items for")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Keep deleted items for", selection: $store.retention) {
                    ForEach(VaultRetention.allCases) { retention in
                        Text(retention == .never ? "Never purge" : retention.title).tag(retention)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
            }
        }
        .padding(16)
    }
}

private struct VaultRow: View {
    let item: VaultItem
    let daysLeft: Int?
    let retention: VaultRetention

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(item.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.originalFolder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .help(item.originalPath)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text("Deleted \(item.deletedAt.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                DaysLeftBadge(daysLeft: daysLeft, retention: retention)
            }
            Text(SizeFormatter.string(item.size))
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}

/// "3 days left" with a small row of dots for the days remaining.
private struct DaysLeftBadge: View {
    let daysLeft: Int?
    let retention: VaultRetention

    var body: some View {
        if let daysLeft {
            HStack(spacing: 3) {
                if retention.rawValue <= 14 {
                    ForEach(0..<retention.rawValue, id: \.self) { index in
                        Circle()
                            .fill(index < daysLeft ? color : Color.secondary.opacity(0.25))
                            .frame(width: 5, height: 5)
                    }
                }
                Text(daysLeft == 0 ? "purging soon" : daysLeft == 1 ? "1 day left" : "\(daysLeft) days left")
                    .font(.caption2)
                    .foregroundStyle(daysLeft <= 1 ? Color.orange : Color.secondary)
            }
        } else {
            Text("kept")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        guard let daysLeft else { return .accentColor }
        return daysLeft <= 1 ? .orange : .accentColor
    }
}

/// Shown at the bottom of the window right after a delete into the Vault.
struct UndoDeletionBanner: View {
    @EnvironmentObject private var model: AppModel
    let undo: UndoDeletion

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Moved to the Vault")
                    .fontWeight(.semibold)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Button("Undo") { model.undoLastDeletion() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("z", modifiers: .command)
            Button {
                model.dismissUndo()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }

    private var detail: String {
        let size = SizeFormatter.string(undo.bytes)
        if undo.count == 1 { return "\(undo.firstName) · \(size)" }
        let others = undo.count - 1
        return "\(undo.firstName) and \(others.formatted()) \(others == 1 ? "other" : "others") · \(size)"
    }
}
