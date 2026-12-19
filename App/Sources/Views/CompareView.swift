import SwiftUI
import AppKit
import MacDiskMapKit

/// Fixed column widths shared by the headers and the rows, so every pane lines up.
private enum Col {
    static let size: CGFloat = 76
    static let delta: CGFloat = 52
    static let items: CGFloat = 48
    static let modified: CGFloat = 110
    static let gutter: CGFloat = 36
    static let rowHeight: CGFloat = 24
}

/// Two panes side by side: the left folder or phone on the left, the right one on the right, with
/// rows lined up by relative path.
struct CompareView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        VStack(spacing: 0) {
            CompareTopBar(session: session)
            Divider()
            CompareToolbar(session: session)
            Divider()
            content
            Divider()
            CompareStatusBar(session: session)
        }
        .frame(minWidth: 900)
        .overlay {
            if session.transferRunning {
                TransferProgressCard(session: session)
            }
        }
        .sheet(isPresented: Binding(get: { session.pending != nil }, set: { if !$0 { session.pending = nil } })) {
            TransferConfirmationSheet(session: session)
        }
        .sheet(item: $session.outcome) { outcome in
            TransferOutcomeSheet(outcome: outcome)
        }
        .sheet(isPresented: Binding(get: { session.pendingDeletion != nil }, set: { if !$0 { session.pendingDeletion = nil } })) {
            if let plan = session.pendingDeletion {
                DeletionConfirmationSheet(
                    plan: plan,
                    sourceName: session.deletionFromLeft ? session.leftName : session.rightName,
                    mode: $model.deletionMode,
                    retention: model.vault.retention,
                    verdicts: model.safetyVerdicts(for: plan),
                    onCancel: { model.cancelPendingDeletion(session) },
                    onConfirm: { model.confirmDeletion(session) }
                )
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if session.left == nil || session.right == nil {
            message(symbol: "rectangle.split.2x1",
                    title: "Choose what to compare",
                    detail: "Pick a folder, drive or Android phone for each side with the Choose menus above.")
        } else {
            switch session.phase {
            case .idle:
                message(symbol: "play.circle", title: "Ready to compare", detail: "Click Compare.")
            case .comparing:
                if session.result == nil {
                    CompareProgressView(session: session)
                } else {
                    CompareRowsView(session: session)
                }
            case .cancelled:
                message(symbol: "xmark.circle", title: "Comparison cancelled", detail: "")
            case .failed(let reason):
                message(symbol: "exclamationmark.triangle", title: "Couldn't compare", detail: reason)
            case .finished:
                CompareRowsView(session: session)
            }
        }
    }

    private func message(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(title).font(.title3)
            if !detail.isEmpty {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if session.canCompare, session.phase != .idle {
                Button("Compare Again") { model.runComparison(session) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Top bar

private struct CompareTopBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            SideHeader(session: session, side: .left)
                .frame(maxWidth: .infinity)
            Divider()
            VStack(spacing: 8) {
                Button {
                    model.swapComparisonSides(session)
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .help("Swap the two sides")
                .disabled(session.transferRunning || session.isRunning)

                if session.isRunning {
                    Button("Cancel") { model.cancelComparison(session) }
                } else {
                    Menu {
                        Button("Rescan Both Sides and Compare") {
                            model.runComparison(session, rescan: [.left, .right])
                        }
                    } label: {
                        Text(session.result == nil ? "Compare" : "Recompare")
                    } primaryAction: {
                        model.runComparison(session)
                    }
                    .fixedSize()
                    .disabled(!session.canCompare)
                    .help("Compare the two sides. Recent scans are reused; the menu rescans both.")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .frame(width: 112)
            Divider()
            SideHeader(session: session, side: .right)
                .frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
    }
}

private struct SideHeader: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession
    let side: PaneSide

    private var endpoint: CompareEndpoint? { session.endpoint(side) }
    private var name: String { side == .left ? session.leftName : session.rightName }
    private var totals: CompareSide? { side == .left ? session.result?.root.left : session.result?.root.right }
    private var scannedAt: Date? { side == .left ? session.leftScannedAt : session.rightScannedAt }
    private var fromCache: Bool { side == .left ? session.leftFromCache : session.rightFromCache }
    private var canReveal: Bool { endpoint?.folderURL != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(side.title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                chooseMenu
                Button {
                    if let url = endpoint?.folderURL { model.revealInFinder(url: url) }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .disabled(!canReveal)
                .help(canReveal ? "Show this folder in Finder" : "Phone storage can't be shown in Finder")
            }
            HStack(spacing: 6) {
                Image(systemName: endpoint?.isPhone == true ? "smartphone" : "folder.fill")
                    .foregroundStyle(Color.accentColor)
                Text(name.isEmpty ? "Choose a folder, drive or phone" : name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let endpoint {
                Text(model.displayPath(for: endpoint))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.displayPath(for: endpoint))
            }
            totalsLine
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var totalsLine: some View {
        if let totals {
            HStack(spacing: 6) {
                Text("\(totals.itemCount.formatted()) items · \(SizeFormatter.string(totals.subtreeSize))")
                    .monospacedDigit()
                if let scannedAt {
                    Text("· \(fromCache ? "saved scan" : "scanned") \(scannedAt.formatted(.relative(presentation: .named)))")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        } else if session.isRunning, endpoint != nil {
            Text("Reading…")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(" ").font(.caption)
        }
    }

    private var chooseMenu: some View {
        Menu {
            Button("Browse for Folder…") {
                model.chooseFolder(for: side, in: session)
            }
            let drives = model.volumes.filter { !$0.isDiskImage }
            if !drives.isEmpty {
                Divider()
                ForEach(drives) { volume in
                    Button {
                        model.setEndpoint(CompareEndpoint.folder(volume.url), side: side, in: session)
                    } label: {
                        Label(volume.name, systemImage: volume.symbolName)
                    }
                }
            }
            if !model.chosenFolders.isEmpty {
                Divider()
                ForEach(model.chosenFolders, id: \.self) { url in
                    Button {
                        model.setEndpoint(CompareEndpoint.folder(url), side: side, in: session)
                    } label: {
                        Label(url.lastPathComponent, systemImage: "folder")
                    }
                }
            }
            if !model.android.phones.isEmpty {
                Divider()
                ForEach(model.android.phones) { phone in
                    if phone.storages.isEmpty {
                        Button {
                        } label: {
                            Label("\(phone.name) (unlock to see its storage)", systemImage: "smartphone")
                        }
                        .disabled(true)
                    }
                    ForEach(phone.storages, id: \.storageID) { storage in
                        Button {
                            model.setEndpoint(CompareEndpoint.phone(phone.ref(for: storage)), side: side, in: session)
                        } label: {
                            Label("\(phone.name) – \(storage.displayName)", systemImage: "smartphone")
                        }
                        .disabled(phone.state != .ready)
                    }
                }
            }
        } label: {
            Text("Choose…")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(session.transferRunning)
        .help("Choose a folder, a drive or a phone for the \(side.title.lowercased()) side")
    }
}

// MARK: Toolbar

private struct CompareToolbar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    private var canAct: Bool {
        session.phase == .finished && !session.selectedIDs.isEmpty && !session.transferRunning && !session.deletionRunning && session.pending == nil && session.pendingDeletion == nil
    }

    var body: some View {
        HStack(spacing: 10) {
            Picker("Show", selection: $session.filter) {
                ForEach(CompareFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .frame(width: 190)
            .onChange(of: session.filter) { _, _ in
                Task { @MainActor in
                    session.rebuildRows()
                }
            }
            Button {
                session.expandAll()
            } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
            }
            .help("Open every folder")
            .disabled(session.result == nil)
            Button {
                session.collapseAll()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("Close every folder")
            .disabled(session.result == nil)
            Button {
                session.selectAllVisible()
            } label: {
                Image(systemName: "checkmark.square")
            }
            .keyboardShortcut("a", modifiers: .command)
            .help("Select every row shown (⌘A)")
            .disabled(session.rows.isEmpty)
            Picker("Compare by", selection: Binding(
                get: { session.options.mode },
                set: { session.userPickedMode = true; session.options.mode = $0 }
            )) {
                ForEach(CompareMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .frame(width: 170)
            .help("Size only ignores dates (useful for a phone and a backup whose copies got new dates). Size and date also treats dates that differ by a whole number of hours as the same, and ignores differences of up to 2 seconds. Contents compares SHA-256 of Mac files only.")

            IgnoreRulesButton(session: session)

            if (session.result?.summary.ignoredCount ?? 0) > 0 {
                Toggle("Show ignored", isOn: Binding(
                    get: { session.showIgnored },
                    set: { session.setShowIgnored($0) }
                ))
                .toggleStyle(.checkbox)
                .help("Show ignored files greyed out. They still don't count as differences.")
            }

            Toggle("Folders first", isOn: Binding(
                get: { session.sort.foldersFirst },
                set: { var next = session.sort; next.foldersFirst = $0; session.applySort(next) }
            ))
            .toggleStyle(.checkbox)
            .help("Keep folders above files at every level")

            if session.sort.field == .size || session.sort.field == .modificationDate {
                Picker("Sort by", selection: Binding(
                    get: { session.sort.side },
                    set: { var next = session.sort; next.side = $0; session.applySort(next) }
                )) {
                    Text("Larger/newer of both").tag(CompareSortSide.both)
                    Text("Left side").tag(CompareSortSide.left)
                    Text("Right side").tag(CompareSortSide.right)
                }
                .fixedSize()
                .help("Which side's size or date to sort by. One-sided rows use the value that exists.")
            }

            Spacer()

            if !session.selectedIDs.isEmpty {
                Text("\(session.selectedIDs.count.formatted()) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Delete Left") { model.beginDeletion(session, fromLeft: true) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(!canAct)
                .help("Delete the selected items from the left side (⇧⌘⌫). Phone items are permanently removed; Mac items go to the Vault.")
            Button("Delete Right") { model.beginDeletion(session, fromLeft: false) }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(!canAct)
                .help("Delete the selected items from the right side (⌥⌘⌫). Phone items are permanently removed; Mac items go to the Vault.")
            Divider().frame(height: 18)
            transferButton(.move, .rightToLeft)
            transferButton(.copy, .rightToLeft)
            Divider().frame(height: 18)
            transferButton(.copy, .leftToRight)
            transferButton(.move, .leftToRight)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func transferButton(_ kind: TransferKind, _ direction: TransferDirection) -> some View {
        let toRight = direction == .leftToRight
        return Button {
            model.beginTransfer(session, direction: direction, kind: kind)
        } label: {
            HStack(spacing: 4) {
                if !toRight { Image(systemName: "arrow.left") }
                Text(kind.verb)
                if toRight { Image(systemName: "arrow.right") }
            }
        }
        .keyboardShortcut(toRight ? .rightArrow : .leftArrow,
                          modifiers: kind == .copy ? [.command, .option] : [.control, .command, .option])
        .disabled(!canAct)
        .help("\(kind.verb) the selected items to the \(toRight ? "right" : "left") side" +
              (kind == .copy ? " (⌥⌘\(toRight ? "→" : "←"))" : " (⌃⌥⌘\(toRight ? "→" : "←"))"))
    }
}

// MARK: Progress

private struct CompareProgressView: View {
    @ObservedObject var session: CompareSession

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(session.stage == .scanning ? "Reading both sides…" : "Comparing…")
                .font(.headline)
            if session.stage == .scanning {
                HStack(alignment: .top, spacing: 40) {
                    sideStatus(title: session.leftName, scan: session.leftScan, cached: session.leftFromCache, at: session.leftScannedAt)
                    sideStatus(title: session.rightName, scan: session.rightScan, cached: session.rightFromCache, at: session.rightScannedAt)
                }
            } else {
                Text("\(session.progress.itemsCompared.formatted()) items")
                    .monospacedDigit()
                Text(session.progress.currentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 420)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sideStatus(title: String, scan: ScanProgress?, cached: Bool, at: Date?) -> some View {
        VStack(spacing: 3) {
            Text(title).fontWeight(.medium).lineLimit(1)
            if cached, let at {
                Text("Using the scan from \(at.formatted(.relative(presentation: .named)))")
                    .foregroundStyle(.secondary)
            } else if let scan {
                Text("\(scan.itemsScanned.formatted()) items found")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text("Scanning…").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: 240)
    }
}

// MARK: Rows

private struct CompareRowsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ColumnTitles(session: session)
                StatusGutterHeader(session: session)
                ColumnTitles(session: session)
            }
            .frame(height: 22)
            .background(.bar)
            Divider()
            if session.rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                    Text(session.filter == .all ? "Nothing to show" : "No items match “\(session.filter.rawValue)”")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // One list for both panes, so rows stay aligned and scrolling and opening folders
                // happen on both sides together.
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(session.rows) { row in
                            CompareRowView(
                                row: row,
                                selected: session.selectedIDs.contains(row.id),
                                toggle: { session.toggleExpanded(row.id) },
                                copyToRight: { act(row, .leftToRight, .copy) },
                                copyToLeft: { act(row, .rightToLeft, .copy) }
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                let flags = NSEvent.modifierFlags
                                session.click(row.id, command: flags.contains(.command), shift: flags.contains(.shift))
                            }
                            .contextMenu { rowMenu(row) }
                        }
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .onKeyPress(.space) {
                    guard model.canQuickLook || QuickLookController.shared.isShowing else { return .ignored }
                    model.toggleQuickLook()
                    return .handled
                }
            }
        }
    }

    @ViewBuilder
    private func rowMenu(_ row: CompareRow) -> some View {
        let hasLeft = row.node.left != nil
        let hasRight = row.node.right != nil
        Button("Copy to Right") { act(row, .leftToRight, .copy) }.disabled(!hasLeft)
        Button("Copy to Left") { act(row, .rightToLeft, .copy) }.disabled(!hasRight)
        Divider()
        Button("Move to Right") { act(row, .leftToRight, .move) }.disabled(!hasLeft)
        Button("Move to Left") { act(row, .rightToLeft, .move) }.disabled(!hasRight)
        Divider()
        Button("Reveal Left in Finder") {
            if let url = row.node.left?.url { model.revealInFinder(url: url) }
        }
        .disabled(!(row.node.left?.isLocal ?? false))
        Button("Reveal Right in Finder") {
            if let url = row.node.right?.url { model.revealInFinder(url: url) }
        }
        .disabled(!(row.node.right?.isLocal ?? false))
        Button("Quick Look") { quickLook(row) }
            .disabled(!((row.node.left?.isLocal ?? false) || (row.node.right?.isLocal ?? false)))
        Divider()
        Button(session.left?.isPhone == true ? "Delete from Left (Phone)…" : "Delete from Left…") {
            actDelete(row, fromLeft: true)
        }
        .disabled(!hasLeft)
        Button(session.right?.isPhone == true ? "Delete from Right (Phone)…" : "Delete from Right…") {
            actDelete(row, fromLeft: false)
        }
        .disabled(!hasRight)
    }

    /// A right-click on a row outside the selection acts on that row alone, like Finder.
    private func act(_ row: CompareRow, _ direction: TransferDirection, _ kind: TransferKind) {
        if !session.selectedIDs.contains(row.id) {
            session.selectedIDs = [row.id]
            session.anchorID = row.id
        }
        model.beginTransfer(session, direction: direction, kind: kind)
    }

    private func quickLook(_ row: CompareRow) {
        if !session.selectedIDs.contains(row.id) {
            session.selectedIDs = [row.id]
            session.anchorID = row.id
        }
        model.toggleQuickLook()
    }

    private func actDelete(_ row: CompareRow, fromLeft: Bool) {
        if !session.selectedIDs.contains(row.id) {
            session.selectedIDs = [row.id]
            session.anchorID = row.id
        }
        model.beginDeletion(session, fromLeft: fromLeft)
    }
}

private struct ColumnTitles: View {
    @ObservedObject var session: CompareSession

    var body: some View {
        HStack(spacing: 0) {
            header("Name", field: .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            header("Size", field: .size, alignment: .trailing)
                .frame(width: Col.size, alignment: .trailing)
            header("Δ", field: .sizeDifference, alignment: .trailing)
                .frame(width: Col.delta, alignment: .trailing)
                .help("Size difference between the two sides")
            Text("Items")
                .frame(width: Col.items, alignment: .trailing)
            header("Modified", field: .modificationDate, alignment: .leading)
                .frame(width: Col.modified, alignment: .leading)
                .padding(.leading, 8)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
    }

    private func header(_ title: String, field: CompareSortField, alignment: Alignment) -> some View {
        let active = session.sort.field == field
        return Button {
            session.clickSort(field)
        } label: {
            HStack(spacing: 2) {
                Text(title)
                    .fontWeight(active ? .semibold : .regular)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                if active {
                    Image(systemName: session.sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help(for: field))
    }

    private func help(for field: CompareSortField) -> String {
        switch field {
        case .name: return "Sort by name"
        case .status: return "Sort by status: differences first (only left, only right, different, identical)"
        case .size: return "Sort by size. Use Sort by in the toolbar to pick the larger of both sides, or a specific side."
        case .sizeDifference: return "Sort by the absolute size difference, biggest mismatches first"
        case .modificationDate: return "Sort by modified date. Use Sort by in the toolbar to pick the newer of both sides, or a specific side."
        }
    }
}

private struct CompareRowView: View {
    let row: CompareRow
    let selected: Bool
    let toggle: () -> Void
    let copyToRight: () -> Void
    let copyToLeft: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            PaneCell(row: row, side: row.node.left, isLeft: true, toggle: toggle)
            StatusGutterCell(node: row.node, copyToRight: copyToRight, copyToLeft: copyToLeft)
            PaneCell(row: row, side: row.node.right, isLeft: false, toggle: toggle)
        }
        .frame(height: Col.rowHeight)
        .overlay {
            Color.accentColor.opacity(selected ? 0.24 : 0).allowsHitTesting(false)
        }
    }
}

/// One side of one row: name, size, item count, date. A blank hatched cell when the item
/// is missing from this side.
private struct PaneCell: View {
    let row: CompareRow
    let side: CompareSide?
    let isLeft: Bool
    let toggle: () -> Void

    private var node: CompareNode { row.node }

    private var deltaText: String {
        let delta = CompareSort.sizeDifference(of: node)
        return delta == 0 ? "—" : SizeFormatter.string(delta)
    }

    var body: some View {
        if let side {
            filled(side)
        } else {
            Rectangle()
                .fill(Color.secondary.opacity(0.10))
                .overlay(alignment: .leading) {
                    Text("not here")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 12)
                }
                .frame(maxWidth: .infinity)
        }
    }

    private func filled(_ side: CompareSide) -> some View {
        let label = CompareStatusStyle.paneLabel(node: node, isLeft: isLeft)
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
                if row.hasChildren {
                    Button(action: toggle) {
                        Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 12, height: Col.rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 12, height: 1)
                }
                Image(systemName: side.kind == .directory ? "folder.fill" : "doc")
                    .foregroundStyle(side.kind == .directory ? Color.accentColor : Color.secondary)
                Text(node.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(label.nameColor)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(SizeFormatter.string(side.displaySize))
                .monospacedDigit()
                .frame(width: Col.size, alignment: .trailing)
            Text(deltaText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: Col.delta, alignment: .trailing)
            Text(side.kind == .directory ? side.itemCount.formatted() : "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: Col.items, alignment: .trailing)
            Text(side.modificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: Col.modified, alignment: .leading)
                .padding(.leading, 8)
        }
        .font(.callout)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(label.tint)
        .opacity(node.status == .ignored ? 0.45 : 1)
    }
}


// MARK: Status gutter

private struct StatusGutterHeader: View {
    @ObservedObject var session: CompareSession

    var body: some View {
        let active = session.sort.field == .status
        return Button {
            session.clickSort(.status)
        } label: {
            HStack(spacing: 1) {
                if active {
                    Image(systemName: session.sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.primary)
                } else {
                    Text("≠")
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by status: differences first (only left, only right, different, identical)")
        .frame(width: Col.gutter)
        .background(Color.secondary.opacity(0.06))
        .overlay(alignment: .leading) { Divider() }
        .overlay(alignment: .trailing) { Divider() }
    }
}

/// Narrow centre column: one coloured symbol for the row pair, Beyond Compare style.
private struct StatusGutterCell: View {
    let node: CompareNode
    let copyToRight: () -> Void
    let copyToLeft: () -> Void

    private var info: CompareGutterInfo { CompareGutter.info(for: node) }

    var body: some View {
        marker
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: Col.gutter, height: Col.rowHeight)
            .background(Color.secondary.opacity(0.05))
            .overlay(alignment: .leading) { Divider() }
            .overlay(alignment: .trailing) { Divider() }
            .help(info.tooltip)
            .contextMenu {
                Button("Copy →") { copyToRight() }
                    .disabled(node.left == nil)
                Button("Copy ←") { copyToLeft() }
                    .disabled(node.right == nil)
            }
    }

    @ViewBuilder
    private var marker: some View {
        switch info.marker {
        case .onlyLeft:
            Image(systemName: "arrow.left")
        case .onlyRight:
            Image(systemName: "arrow.right")
        case .identical:
            Text("=")
        case .different:
            Text("≠")
        case .pointsLeft:
            HStack(spacing: 1) {
                Image(systemName: "arrow.left")
                    .font(.system(size: 8, weight: .bold))
                Text("≠")
            }
        case .pointsRight:
            HStack(spacing: 1) {
                Text("≠")
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
            }
        case .unreadable:
            Image(systemName: "lock.fill")
        case .ignored:
            Image(systemName: "eye.slash")
        }
    }

    private var color: Color {
        switch info.marker {
        case .identical, .ignored: return Color.secondary
        default: return CompareStatusStyle.color(info.status)
        }
    }
}

// MARK: Status bar

private struct CompareStatusBar: View {
    @ObservedObject var session: CompareSession

    var body: some View {
        HStack(spacing: 14) {
            if let summary = session.result?.summary {
                Text("\(summary.differenceCount.formatted()) differences")
                    .fontWeight(.medium)
                legend("Only in left", count: summary[.onlyInLeft], status: .onlyInLeft)
                legend("Only in right", count: summary[.onlyInRight], status: .onlyInRight)
                legend("Changed", count: summary[.differentSize] + summary[.differentDate] + summary[.differentContent] + summary[.typeMismatch], status: .differentSize)
                legend("Identical", count: summary[.identical], status: .identical)
                if summary.ignoredCount > 0 {
                    Button {
                        session.setShowIgnored(!session.showIgnored)
                    } label: {
                        Text("\(summary.ignoredCount.formatted()) ignored")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(session.showIgnored ? "Hide ignored files" : "Show ignored files greyed out")
                }
            } else if session.isRunning {
                Text(session.stage == .scanning ? "Reading…" : "Comparing…")
            }
            Spacer()
            if let notice = session.notice {
                Text(notice)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.orange)
            } else if !session.selectedIDs.isEmpty {
                Text("\(session.selectedIDs.count.formatted()) selected · \(SizeFormatter.string(max(session.selectedSize(from: .left), session.selectedSize(from: .right))))")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func legend(_ title: String, count: Int, status: CompareStatus) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(CompareStatusStyle.color(status))
                .frame(width: 7, height: 7)
            Text("\(title): \(count.formatted())")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Status styling

enum CompareStatusStyle {
    static func color(_ status: CompareStatus) -> Color {
        switch status {
        case .identical, .folderIdentical: return .green
        case .onlyInLeft: return .blue
        case .onlyInRight: return .purple
        case .differentSize, .differentDate, .differentContent: return .orange
        case .typeMismatch: return .red
        case .folderWithDifferences: return .orange
        case .unreadable, .ignored: return .gray
        }
    }

    static func symbol(_ status: CompareStatus) -> String {
        switch status {
        case .identical, .folderIdentical: return "equal.circle"
        case .onlyInLeft: return "arrow.left.circle"
        case .onlyInRight: return "arrow.right.circle"
        case .differentSize: return "arrow.up.arrow.down.circle"
        case .differentDate: return "clock.badge.exclamationmark"
        case .differentContent: return "exclamationmark.circle"
        case .typeMismatch: return "xmark.octagon"
        case .folderWithDifferences: return "folder.badge.gearshape"
        case .unreadable: return "lock.circle"
        case .ignored: return "eye.slash"
        }
    }

    struct PaneLabel {
        let text: String
        let symbol: String
        let color: Color
        let tint: Color
        let nameColor: Color
    }

    /// What one pane says about a row, from that side's point of view ("Newer", "Larger", "Only here").
    static func paneLabel(node: CompareNode, isLeft: Bool) -> PaneLabel {
        let status = node.status
        let color = color(status)
        var text = status.title
        switch status {
        case .identical, .folderIdentical:
            text = "Same"
        case .onlyInLeft, .onlyInRight:
            text = "Only here"
        case .differentDate:
            let l = node.left?.modificationDate ?? .distantPast
            let r = node.right?.modificationDate ?? .distantPast
            if l == r { text = "Date differs" } else { text = (isLeft ? l > r : r > l) ? "Newer" : "Older" }
        case .differentSize:
            let l = node.left?.logicalSize ?? 0
            let r = node.right?.logicalSize ?? 0
            text = (isLeft ? l > r : r > l) ? "Larger" : "Smaller"
        case .differentContent:
            text = "Content differs"
        case .typeMismatch:
            text = "Type differs"
        case .folderWithDifferences:
            text = "Differs"
        case .unreadable:
            text = "Unreadable"
        case .ignored:
            text = "Ignored"
        }

        var tint = Color.clear
        switch status {
        case .onlyInLeft: tint = isLeft ? Color.blue.opacity(0.12) : .clear
        case .onlyInRight: tint = isLeft ? .clear : Color.purple.opacity(0.12)
        case .differentSize, .differentDate, .differentContent, .folderWithDifferences: tint = Color.orange.opacity(0.10)
        case .typeMismatch: tint = Color.red.opacity(0.12)
        default: break
        }
        let nameColor: Color = (status == .identical || status == .folderIdentical) ? .primary : color
        return PaneLabel(text: text, symbol: symbol(status), color: color, tint: tint, nameColor: nameColor)
    }
}

// MARK: Transfer sheets

/// Shows what a copy or move will do and waits for the go-ahead. Nothing is written, replaced or
/// removed before the user presses the button here.
private struct TransferConfirmationSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        if let pending = session.pending {
            sheet(pending)
        } else {
            EmptyView()
        }
    }

    private func sheet(_ pending: PendingTransfer) -> some View {
        let plan = pending.plan
        let kind = plan.kind
        let toRight = plan.direction == .leftToRight
        let conflicts = plan.conflicts
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(kind.verb) \(summaryCount(plan)) to the \(toRight ? "right" : "left")?")
                .font(.title3.weight(.semibold))
            Text("From “\(pending.sourceName)” to “\(pending.targetName)”.")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 3) {
                if plan.fileCount > 0 {
                    Text("\(plan.fileCount.formatted()) \(plan.fileCount == 1 ? "file" : "files") · \(SizeFormatter.string(plan.totalBytes))")
                        .fontWeight(.medium)
                }
                if plan.folderCount > 0 {
                    Text("\(plan.folderCount.formatted()) \(plan.folderCount == 1 ? "folder" : "folders") will be created")
                }
                if plan.removeOnlyCount > 0 {
                    Text("\(plan.removeOnlyCount.formatted()) \(plan.removeOnlyCount == 1 ? "file is" : "files are") already on the other side and will just be removed from here")
                }
                if plan.identicalCount > 0 {
                    Text("\(plan.identicalCount.formatted()) identical \(plan.identicalCount == 1 ? "file is" : "files are") left alone")
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(warnings(pending), id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !conflicts.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(conflicts.count.formatted()) \(conflicts.count == 1 ? "file exists" : "files exist") on both sides with different contents")
                                .fontWeight(.medium)
                            Spacer()
                            Text("For all:")
                                .foregroundStyle(.secondary)
                            ForEach(ConflictResolution.allCases, id: \.self) { choice in
                                Button(choice.title) { session.setResolutionForAll(choice) }
                            }
                        }
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(conflicts) { item in
                                    conflictRow(item, pending: pending)
                                    Divider()
                                }
                            }
                        }
                        .frame(height: min(CGFloat(conflicts.count) * 44 + 4, 190))
                    }
                    .padding(4)
                }
            }

            if !plan.blocked.isEmpty {
                DisclosureGroup("\(plan.blocked.count.formatted()) can't be transferred") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(plan.blocked.prefix(50)) { blocked in
                            Text("\(blocked.relativePath) — \(blocked.reason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            DisclosureGroup("Items (\(plan.items.count.formatted()))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(plan.items.prefix(300)) { item in
                            HStack {
                                Image(systemName: item.action == .createFolder ? "folder" : "doc")
                                    .foregroundStyle(.secondary)
                                Text(item.source.relativePath)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                if item.action == .copyFile {
                                    Text(SizeFormatter.string(item.size)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .font(.caption)
                        }
                        if plan.items.count > 300 {
                            Text("and \((plan.items.count - 300).formatted()) more")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(height: 110)
            }

            HStack {
                Spacer()
                Button("Cancel") { model.cancelPendingTransfer(session) }
                    .keyboardShortcut(.cancelAction)
                Button(kind.verb) { model.confirmTransfer(session) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!pending.hasWork)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    private func summaryCount(_ plan: TransferPlan) -> String {
        let count = plan.items.filter { $0.action != .createFolder }.count
        if count == 0 { return "nothing" }
        return "\(count.formatted()) \(count == 1 ? "item" : "items")"
    }

    private func conflictRow(_ item: TransferItem, pending: PendingTransfer) -> some View {
        let source = item.source.side
        let existing = item.existing?.side
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.source.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("This side: \(describe(source))  ·  Other side: \(existing.map(describe) ?? "—")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Picker("", selection: Binding(
                get: { pending.resolution(for: item.id) },
                set: { session.setResolution($0, for: item.id) }
            )) {
                ForEach(ConflictResolution.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .labelsHidden()
            .frame(width: 110)
        }
        .padding(.vertical, 4)
    }

    private func describe(_ side: CompareSide) -> String {
        let date = side.modificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "no date"
        return "\(SizeFormatter.string(side.logicalSize)), \(date)"
    }

    private func warnings(_ pending: PendingTransfer) -> [String] {
        var lines: [String] = []
        if pending.plan.kind == .move {
            if pending.sourceIsPhone {
                lines.append("Moved items are deleted from the phone once they've been copied and checked. A phone has no Trash, so this can't be undone.")
            } else {
                lines.append("Originals are removed from “\(pending.sourceName)” once the copy is checked. On the Mac they go to the Trash.")
            }
        }
        if pending.replacingCount > 0 {
            lines.append(pending.targetIsPhone
                         ? "\(pending.replacingCount.formatted()) replaced \(pending.replacingCount == 1 ? "file" : "files") on the phone will be permanently deleted."
                         : "\(pending.replacingCount.formatted()) replaced \(pending.replacingCount == 1 ? "file" : "files") will be moved to the Trash.")
        }
        if pending.sourceIsPhone || pending.targetIsPhone {
            lines.append("Keep the phone unlocked and plugged in until this finishes. It can't do anything else meanwhile.")
        }
        return lines
    }
}

/// Covers the comparison while a transfer runs.
private struct TransferProgressCard: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: CompareSession

    var body: some View {
        let progress = session.transferProgress ?? TransferProgress()
        ZStack {
            Color.black.opacity(0.25)
            VStack(alignment: .leading, spacing: 10) {
                Text(session.transferKind == .copy ? "Copying…" : "Moving…")
                    .font(.headline)
                ProgressView(value: progress.fraction)
                    .frame(width: 380)
                HStack {
                    Text("\(progress.filesDone.formatted()) of \(progress.filesTotal.formatted()) files")
                    Spacer()
                    Text("\(SizeFormatter.string(progress.bytesDone)) of \(SizeFormatter.string(progress.bytesTotal))")
                }
                .font(.caption)
                .monospacedDigit()
                Text(progress.currentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 380, alignment: .leading)
                HStack {
                    Spacer()
                    Button("Cancel") { model.cancelTransfer(session) }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(radius: 12)
        }
    }
}

/// What went wrong (or was cancelled) in a transfer.
private struct TransferOutcomeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let outcome: TransferOutcome

    var body: some View {
        let report = outcome.report
        VStack(alignment: .leading, spacing: 12) {
            Text(report.cancelled ? "\(outcome.kind.verb) cancelled" : "\(outcome.kind.verb) finished with problems")
                .font(.title3.weight(.semibold))
            Text("\(report.filesCopied.formatted()) \(report.filesCopied == 1 ? "file" : "files") done · \(report.skipped.count.formatted()) skipped · \(report.failures.count.formatted()) failed")
                .foregroundStyle(.secondary)
            if outcome.kind == .move {
                Text("Anything that wasn't copied and checked has been left where it was.")
                    .font(.callout)
            }
            if !report.failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report.failures.prefix(100)) { failure in
                            VStack(alignment: .leading, spacing: 1) {
                                if !failure.relativePath.isEmpty {
                                    Text(failure.relativePath).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                }
                                Text(failure.message).foregroundStyle(.secondary)
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 160)
            }
            HStack {
                Spacer()
                Button("OK") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
