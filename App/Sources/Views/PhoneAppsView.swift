import SwiftUI
import MacDiskMapKit

/// Sidebar row under a phone: "Apps", with what the Apps view needs next.
struct PhoneAppsRow: View {
    let state: PhoneAppsState
    let connected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Apps")
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if state.phase.isWorking {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .padding(.leading, 12)
        .opacity(connected ? 1 : 0.6)
        .help("Installed apps and the space they use, read over USB debugging")
    }

    private var caption: String {
        switch state.phase {
        case .debuggingOff: return "Turn on USB debugging"
        case .waitingForApproval: return "Tap Allow on the phone"
        case .unauthorized: return "Not allowed on the phone"
        case .busy: return "In use by adb"
        case .failed: return state.report == nil ? "Couldn't read apps" : ""
        default:
            guard let report = state.report else { return "" }
            let total = report.apps.reduce(Int64(0)) { $0 + $1.totalBytes }
            return "\(report.apps.count) apps · \(SizeFormatter.string(total))"
        }
    }
}

/// A phone's apps with their app, data and cache sizes, a breakdown of the phone's used space,
/// and a treemap. User apps can be uninstalled or have their data cleared, after a confirmation.
struct PhoneAppsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: AndroidDeviceStore
    let phoneKey: String

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", user = "Your Apps", system = "System"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var sortOrder = [KeyPathComparator(\AndroidAppUsage.totalBytes, order: .reverse)]
    @State private var selection: Set<AndroidAppUsage.ID> = []
    @State private var pendingRemoval: PendingAppRemoval?

    var body: some View {
        let state = store.appsState(phoneKey)
        VStack(spacing: 0) {
            if let removal = store.appRemovals[phoneKey] {
                AppRemovalStrip(progress: removal) { store.dismissRemoval(phoneKey) }
            }
            if let report = state.report {
                if state.phase != .loaded {
                    statusStrip(state)
                }
                loadedBody(report, state: state)
            } else {
                statusBody(state)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { load(force: false) }
        .onChange(of: state.phase) { _, phase in
            if phase == .idle { load(force: false) }
        }
        .sheet(item: $pendingRemoval) { pending in
            AppRemovalConfirmSheet(pending: pending, warning: warning(pending)) {
                pendingRemoval = nil
                startRemoval(pending)
            } onCancel: {
                pendingRemoval = nil
            }
        }
    }

    // MARK: Uninstall / Clear Data

    private var canRemove: Bool {
        store.appRemovals[phoneKey]?.isRunning != true && !store.appsState(phoneKey).phase.isWorking
    }

    private func warning(_ pending: PendingAppRemoval) -> String {
        let one = pending.items.count == 1
        switch pending.action {
        case .uninstall:
            return one
                ? "This uninstalls the app and deletes all its data from the phone. It can't be undone."
                : "This uninstalls the apps and deletes all their data from the phone. It can't be undone."
        case .clearData:
            return (one ? "This deletes all the app's data" : "This deletes all the data of these apps")
                + " from the phone (sign-ins, settings, downloads, databases and cache), as if freshly installed. It can't be undone."
        }
    }

    /// Only user-installed apps are ever offered; system apps in the selection are skipped.
    private func requestRemoval(_ action: AppRemovalAction, ids: Set<AndroidAppUsage.ID>, from list: [AndroidAppUsage]) {
        guard canRemove else { return }
        let picked = list.filter { ids.contains($0.id) }
        let user = picked.filter { $0.kind == .user }
        guard !user.isEmpty else { return }
        pendingRemoval = PendingAppRemoval(
            action: action,
            items: user.map { AppRemovalItem(id: $0.packageName, name: $0.name, bytes: action == .uninstall ? $0.totalBytes : $0.dataBytes + $0.cacheBytes) },
            skippedSystemApps: picked.count - user.count)
    }

    private func startRemoval(_ pending: PendingAppRemoval) {
        let key = phoneKey
        if pending.action == .uninstall {
            selection.subtract(pending.items.map(\.id))
        }
        store.runAppRemoval(key, action: pending.action, items: pending.items) { [model] in
            model.loadPhoneApps(key, force: true)
        }
    }

    private func load(force: Bool) {
        let key = phoneKey
        Task { @MainActor in model.loadPhoneApps(key, force: force) }
    }

    private var phoneName: String { store.phone(phoneKey)?.name ?? "the phone" }

    // MARK: Status

    @ViewBuilder
    private func statusBody(_ state: PhoneAppsState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch state.phase {
                case .debuggingOff:
                    EnableUSBDebuggingSteps(phoneName: phoneName)
                    Button("Check Again") {
                        store.refresh()
                        load(force: true)
                    }
                case .waitingForApproval:
                    approvalPrompt
                case .connecting, .loading, .idle:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(state.phase == .loading ? "Reading app sizes from \(phoneName)…" : "Connecting to \(phoneName) over USB debugging…")
                    }
                case .unauthorized:
                    message(title: "USB debugging wasn't allowed", detail: ADBError.unauthorized.localizedDescription)
                case .busy(let owner):
                    message(title: "USB debugging is in use", detail: ADBError.busy(owner: owner).localizedDescription)
                    Text("To let MacDiskMap read through an adb server instead, install Android platform tools with Homebrew (brew install --cask android-platform-tools); MacDiskMap finds adb there, in Android Studio's SDK, or under ANDROID_HOME.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                case .failed(let reason):
                    message(title: "Couldn't read the phone's apps", detail: reason)
                case .loaded:
                    EmptyView()
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private var approvalPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Look at your phone", systemImage: "candybarphone")
                .font(.title2)
            Text("Unlock it and tap **Allow** on “Allow USB debugging?”. Tick **Always allow from this computer** so it doesn't ask every time.")
            Text("The prompt shows a fingerprint of MacDiskMap's key, not of Android Studio or adb.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ProgressView().controlSize(.small)
        }
    }

    private func message(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2)
            Text(detail)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { load(force: true) }
        }
    }

    /// Thin strip above a kept report while reloading or after a failure.
    @ViewBuilder
    private func statusStrip(_ state: PhoneAppsState) -> some View {
        HStack(spacing: 8) {
            switch state.phase {
            case .connecting, .loading, .idle:
                ProgressView().controlSize(.small)
                Text("Refreshing…")
            case .waitingForApproval:
                ProgressView().controlSize(.small)
                Text("Tap Allow on “Allow USB debugging?” on the phone")
            case .debuggingOff:
                Text("USB debugging is off. Showing the last result.")
            case .unauthorized:
                Text(ADBError.unauthorized.localizedDescription)
            case .busy(let owner):
                Text(ADBError.busy(owner: owner).localizedDescription)
            case .failed(let reason):
                Text(reason)
            case .loaded:
                EmptyView()
            }
            Spacer()
        }
        .font(.callout)
        .lineLimit(2)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.10))
    }

    // MARK: Results

    private func rows(_ report: AndroidAppsReport) -> [AndroidAppUsage] {
        let filtered: [AndroidAppUsage]
        switch filter {
        case .all: filtered = report.apps
        case .user: filtered = report.apps.filter { $0.kind == .user }
        case .system: filtered = report.apps.filter { $0.kind == .system }
        }
        return filtered.sorted(using: sortOrder)
    }

    @ViewBuilder
    private func loadedBody(_ report: AndroidAppsReport, state: PhoneAppsState) -> some View {
        let shown = rows(report)
        // One stack, like the scan results: header stays below the toolbar, table fills the rest.
        // A loose group of views lets Table promote itself to a NavigationSplitView column and
        // collapses the sidebar.
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(report)).font(.title3.weight(.semibold))
                        Text(subtitle(report, state: state))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    Button {
                        load(force: true)
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(state.phase.isWorking)
                }
                StorageBreakdownView(report: report)
                ForEach(report.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(.bar)

            if report.apps.isEmpty {
                VStack(spacing: 8) {
                    Text("No per-app sizes yet").font(.title3)
                    Text(report.diskStats.appListProblem ?? "Android didn't report any apps.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Same shape as ResultsSplitView: the Table lives inside its own view, not as a
                // direct child of HSplitView. A bare Table is promoted to a NavigationSplitView
                // column, which hides the sidebar and lets the rows run under the title bar.
                PhoneAppsResultsSplit(apps: shown, selection: $selection, sortOrder: $sortOrder,
                                      canRemove: canRemove) { action, ids in
                    requestRemoval(action, ids: ids, from: shown)
                }
                HStack {
                    Text("App sizes are Android's own figures, which it updates about once a day while the phone is charging and idle. Data doesn't include cache. Only apps you installed can be uninstalled or cleared.")
                    Spacer()
                    let selectedUser = shown.filter { selection.contains($0.id) && $0.kind == .user }.count
                    Button("Clear Data…") { requestRemoval(.clearData, ids: selection, from: shown) }
                        .controlSize(.small)
                        .disabled(selectedUser == 0 || !canRemove)
                        .help("Delete the data of the selected apps you installed; the apps stay installed")
                    Button(selectedUser > 1 ? "Uninstall \(selectedUser) Apps…" : "Uninstall…") {
                        requestRemoval(.uninstall, ids: selection, from: shown)
                    }
                    .controlSize(.small)
                    .disabled(selectedUser == 0 || !canRemove)
                    .help("Uninstall the selected apps you installed, with their data")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.bar)
            }
        }
    }

    private func title(_ report: AndroidAppsReport) -> String {
        var parts = [report.model ?? phoneName]
        if let version = report.androidVersion { parts.append("Android \(version)") }
        return parts.joined(separator: " · ")
    }

    private func subtitle(_ report: AndroidAppsReport, state: PhoneAppsState) -> String {
        var parts = ["\(report.apps.count) apps (\(report.userAppCount) yours, \(report.systemAppCount) system)"]
        if let date = state.loadedAt { parts.append("read \(date.formatted(date: .omitted, time: .shortened))") }
        if let source = state.source { parts.append("via \(source)") }
        return parts.joined(separator: " · ")
    }
}

/// The used space split into Apps, App data, Cache, Media & files, Other and System.
struct StorageBreakdownView: View {
    let report: AndroidAppsReport

    var body: some View {
        let total = max(1, report.categoriesTotal)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(report.categories) { category in
                        Rectangle()
                            .fill(Self.color(category.kind))
                            .frame(width: max(0, geo.size.width * CGFloat(Double(category.bytes) / Double(total)) - 1))
                            .help("\(category.kind.rawValue): \(SizeFormatter.string(category.bytes))\n\(category.detail)")
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .clipShape(RoundedRectangle(cornerRadius: 3))

            HStack(spacing: 14) {
                ForEach(report.categories) { category in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Self.color(category.kind))
                            .frame(width: 10, height: 10)
                        Text(category.kind.rawValue)
                        Text(SizeFormatter.string(category.bytes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .help(category.detail)
                }
            }
            .font(.caption)
            if let used = report.sharedStorageUsed {
                Text(explanation(used: used))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func explanation(used: Int64) -> String {
        var text = "Internal storage used: \(SizeFormatter.string(used))"
        if let total = report.sharedStorageTotal { text += " of \(SizeFormatter.string(total))" }
        text += ". File Transfer only shows Media & files; apps, app data and cache are only visible here."
        if let system = report.categories.first(where: { $0.kind == .system }) {
            text += " System (\(SizeFormatter.string(system.bytes))) is on separate partitions; Android's Settings adds it to the used space."
        }
        return text
    }

    static func color(_ kind: StorageCategory.Kind) -> Color {
        let index = StorageCategory.Kind.allCases.firstIndex(of: kind) ?? 0
        return MacDiskMapPalette.color(at: index)
    }
}

/// Outline + treemap of the scan results, but for installed apps. The Table is wrapped in its
/// own view the same way OutlineView wraps the file list, so NavigationSplitView doesn't treat
/// it as a third column and collapse the sidebar.
struct PhoneAppsResultsSplit: View {
    let apps: [AndroidAppUsage]
    @Binding var selection: Set<AndroidAppUsage.ID>
    @Binding var sortOrder: [KeyPathComparator<AndroidAppUsage>]
    var canRemove = false
    var onRemove: (AppRemovalAction, Set<AndroidAppUsage.ID>) -> Void = { _, _ in }

    var body: some View {
        HSplitView {
            PhoneAppsTable(apps: apps, selection: $selection, sortOrder: $sortOrder,
                           canRemove: canRemove, onRemove: onRemove)
                .frame(minWidth: 380)
            AppsTreemap(apps: apps, selection: $selection)
                .frame(minWidth: 320)
        }
    }
}

private struct PhoneAppsTable: View {
    let apps: [AndroidAppUsage]
    @Binding var selection: Set<AndroidAppUsage.ID>
    @Binding var sortOrder: [KeyPathComparator<AndroidAppUsage>]
    let canRemove: Bool
    let onRemove: (AppRemovalAction, Set<AndroidAppUsage.ID>) -> Void

    var body: some View {
        Table(apps, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { app in
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).lineLimit(1)
                    Text(app.packageName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(app.packageName)
            }
            .width(min: 180, ideal: 260)
            TableColumn("Type", value: \.kindLabel) { app in
                Text(app.kindLabel).foregroundStyle(.secondary)
            }
            .width(min: 50, ideal: 60)
            TableColumn("App", value: \.appBytes) { app in sizeText(app.appBytes) }
                .width(min: 60, ideal: 80)
            TableColumn("Data", value: \.dataBytes) { app in sizeText(app.dataBytes) }
                .width(min: 60, ideal: 80)
            TableColumn("Cache", value: \.cacheBytes) { app in sizeText(app.cacheBytes) }
                .width(min: 60, ideal: 80)
            TableColumn("Total", value: \.totalBytes) { app in
                sizeText(app.totalBytes).fontWeight(.semibold)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: AndroidAppUsage.ID.self) { ids in
            let user = apps.filter { ids.contains($0.id) && $0.kind == .user }.count
            if !ids.isEmpty {
                Button(user > 1 ? "Uninstall \(user) Apps…" : "Uninstall…") { onRemove(.uninstall, ids) }
                    .disabled(user == 0 || !canRemove)
                Button("Clear Data…") { onRemove(.clearData, ids) }
                    .disabled(user == 0 || !canRemove)
            }
        }
    }

    private func sizeText(_ bytes: Int64) -> Text {
        Text(SizeFormatter.string(bytes)).monospacedDigit()
    }
}

/// Treemap of apps by total size; click a tile to select the app in the table.
struct AppsTreemap: View {
    let apps: [AndroidAppUsage]
    @Binding var selection: Set<AndroidAppUsage.ID>

    var body: some View {
        GeometryReader { geo in
            let shown = Array(apps.filter { $0.totalBytes > 0 }
                .sorted { $0.totalBytes > $1.totalBytes }
                .prefix(400))
            let rects = TreemapLayout.squarified(weights: shown.map { Double($0.totalBytes) },
                                                 in: LayoutRect(x: 0, y: 0, width: geo.size.width, height: geo.size.height))
            ZStack(alignment: .topLeading) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, app in
                    let rect = rects[index].insetBy(0.5)
                    if !rect.isEmpty {
                        tile(app, index: index, rect: rect)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.x, y: rect.y)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func tile(_ app: AndroidAppUsage, index: Int, rect: LayoutRect) -> some View {
        let selected = selection.contains(app.id)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(MacDiskMapPalette.color(at: index))
            if rect.width > 60 && rect.height > 30 {
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.caption).lineLimit(1)
                    Text(SizeFormatter.string(app.totalBytes)).font(.caption2).monospacedDigit()
                }
                .foregroundStyle(MacDiskMapPalette.labelColor(for: index))
                .padding(4)
            }
            if selected {
                Rectangle().strokeBorder(Color.white, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { selection = [app.id] }
        .help("\(app.name)\n\(app.packageName)\nApp \(SizeFormatter.string(app.appBytes)) · Data \(SizeFormatter.string(app.dataBytes)) · Cache \(SizeFormatter.string(app.cacheBytes))")
    }
}

/// How to turn on USB debugging, with Xiaomi (MIUI/HyperOS) menu names first since that's the phone in use.
struct EnableUSBDebuggingSteps: View {
    let phoneName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Turn on USB debugging to see apps", systemImage: "square.grid.2x2")
                .font(.title2)
            Text("Android doesn't share installed apps over File Transfer. With USB debugging on, MacDiskMap can read each app's size from Android's storage statistics. It only reads: nothing is installed, removed or changed.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            step(1, "On \(phoneName), open **Settings › About phone** and tap **MIUI version** (or **OS version** on HyperOS, **Build number** on most other phones) seven times, until it says you're a developer.")
            step(2, "Open **Settings › Additional settings › Developer options** (on most phones **Settings › System › Developer options**) and turn on **USB debugging**. Xiaomi's separate **USB debugging (Security settings)** switch isn't needed for this.")
            step(3, "Keep the phone unlocked and plugged in. When **Allow USB debugging?** appears, tick **Always allow from this computer** and tap **Allow**.")
            Text("If an adb server is running on this Mac (from Android Studio or Android platform tools), MacDiskMap uses it instead.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
