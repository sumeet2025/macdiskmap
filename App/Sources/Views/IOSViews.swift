import SwiftUI
import MacDiskMapKit

// MARK: - Sidebar

/// "iPhone" sidebar section: each device (click for its storage overview), then Camera Roll and Apps.
struct IOSSidebarSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: IOSDeviceStore

    var body: some View {
        if !store.devices.isEmpty {
            Section(store.devices.allSatisfy { $0.deviceClass != "iPad" } ? "iPhone" : "iPhone & iPad") {
                ForEach(store.devices) { device in
                    IOSDeviceHeader(device: device, report: model.iosStorageReport(device.udid))
                        .tag(SidebarItem.iosDevice(device.udid))
                        .contextMenu { menu(device) }
                    if device.state == .ready || model.sessions[device.cameraSessionKey] != nil {
                        HStack {
                            IOSSubRow(title: "Camera Roll", symbol: "photo.on.rectangle", caption: "", connected: device.isConnected,
                                      help: "Photos and videos in the Camera Roll (DCIM), read over USB")
                            Spacer(minLength: 4)
                            ScanStateBadge(session: model.sessions[device.cameraSessionKey])
                        }
                        .tag(SidebarItem.iosCamera(device.cameraSessionKey))
                        .contextMenu { menu(device) }
                    }
                    if device.state == .ready || store.appsState(device.udid).apps != nil {
                        let state = store.appsState(device.udid)
                        HStack {
                            IOSSubRow(title: "Apps", symbol: "square.grid.2x2", caption: appsCaption(state), connected: device.isConnected,
                                      help: "Installed apps and the space they and their data use")
                            Spacer(minLength: 4)
                            if state.phase.isWorking { ProgressView().controlSize(.small) }
                        }
                        .tag(SidebarItem.iosApps(device.udid))
                        .contextMenu { menu(device) }
                    }
                }
            }
        }
    }

    private func appsCaption(_ state: IOSAppsState) -> String {
        if case .failed = state.phase, state.apps == nil { return "Couldn't read apps" }
        guard let list = state.apps else { return "" }
        let total = list.reduce(Int64(0)) { $0 + $1.totalBytes }
        return "\(list.count) apps · \(SizeFormatter.string(total))"
    }

    @ViewBuilder
    private func menu(_ device: IOSDeviceEntry) -> some View {
        if device.isConnected {
            Button("Read Again") { store.connect(device.udid) }
        } else {
            Button("Remove from Sidebar") { model.forgetIOSDevice(device.udid) }
        }
    }
}

struct IOSDeviceHeader: View {
    @EnvironmentObject private var model: AppModel
    let device: IOSDeviceEntry
    let report: IOSStorageReport?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: device.symbolName)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(device.name).lineLimit(1)
                    if device.state == .connecting { ProgressView().controlSize(.mini) }
                }
                if let usage = device.usage, let fraction = usage.usedFraction, let used = usage.usedBytes,
                   let total = usage.totalDiskCapacity {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(fraction > 0.9 ? .red : .accentColor)
                    Text("\(SizeFormatter.string(used)) used of \(SizeFormatter.string(total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !device.state.caption.isEmpty {
                    Text(device.state.caption)
                        .font(.caption)
                        .foregroundStyle(device.state.isWarning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                }
            }
        }
        .padding(.vertical, 3)
        .opacity(device.isConnected ? 1 : 0.6)
        .help([device.name, device.productType, device.osVersion.map { "iOS \($0)" }].compactMap { $0 }.joined(separator: " · "))
    }
}

struct IOSSubRow: View {
    let title: String
    let symbol: String
    let caption: String
    let connected: Bool
    let help: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
        .padding(.leading, 12)
        .opacity(connected ? 1 : 0.6)
        .help(help)
    }
}

// MARK: - Storage overview

/// Bar of the used space split into Apps, App data, Photos & videos, System and Other, with free space.
struct IOSStorageBar: View {
    let report: IOSStorageReport

    var body: some View {
        let total = max(1, report.totalBytes ?? report.categoriesTotal)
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
                .background(Color.secondary.opacity(0.15))
            }
            .frame(height: 16)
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
                if let free = report.freeBytes {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.secondary.opacity(0.15))
                            .frame(width: 10, height: 10)
                        Text("Free")
                        Text(SizeFormatter.string(free))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.caption)
        }
    }

    static func color(_ kind: IOSStorageCategory.Kind) -> Color {
        MacDiskMapPalette.color(at: IOSStorageCategory.Kind.allCases.firstIndex(of: kind) ?? 0)
    }
}

/// Detail view for the device row: storage overview, or what to do on the device.
struct IOSDeviceOverviewView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: IOSDeviceStore
    let udid: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let device = store.device(udid) {
                    header(device)
                    if device.state != .ready && device.state != .connecting {
                        stateMessage(device)
                    }
                    if let report = model.iosStorageReport(udid) {
                        storage(report, device: device)
                    } else if device.state == .connecting {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Reading \(device.name)…")
                        }
                    }
                } else {
                    Text("This device isn't connected any more.")
                        .foregroundStyle(.secondary)
                }
                if let problem = store.serviceProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private func header(_ device: IOSDeviceEntry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Label(device.name, systemImage: device.symbolName)
                    .font(.title2)
                let details = [device.productType, device.osVersion.map { "iOS \($0)" },
                               device.readAt.map { "read \($0.formatted(date: .omitted, time: .shortened))" },
                               device.source.map { "via \($0)" }].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                store.connect(udid)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(!device.isConnected || device.state == .connecting)
        }
    }

    @ViewBuilder
    private func storage(_ report: IOSStorageReport, device: IOSDeviceEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let used = report.usedBytes, let total = report.totalBytes {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(SizeFormatter.string(used)).font(.title.weight(.semibold)).monospacedDigit()
                    Text("used of \(SizeFormatter.string(total))").foregroundStyle(.secondary)
                    if let free = report.freeBytes {
                        Text("· \(SizeFormatter.string(free)) free").foregroundStyle(.secondary)
                    }
                }
            }
            IOSStorageBar(report: report)
            ForEach(report.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    model.sidebarSelection = .iosApps(udid)
                } label: {
                    Label("Show Apps", systemImage: "square.grid.2x2")
                }
                Button {
                    model.sidebarSelection = .iosCamera(device.cameraSessionKey)
                } label: {
                    Label("Scan Camera Roll", systemImage: "photo.on.rectangle")
                }
            }
            .disabled(!device.isConnected)
            .padding(.top, 4)
            Text("MacDiskMap reads storage figures, the app list and the Camera Roll. The only change it can make on the \(device.kindName) is uninstalling apps you pick in Apps, after you confirm. Figures are iOS's own and can lag behind Settings › General › \(device.kindName) Storage.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func stateMessage(_ device: IOSDeviceEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch device.state {
            case .needsTrust:
                Label("Trust this Mac on your \(device.kindName)", systemImage: "lock.iphone")
                    .font(.title3.weight(.semibold))
                IOSTrustSteps(kind: device.kindName)
            case .denied:
                Label("The \(device.kindName) doesn't trust this Mac", systemImage: "hand.raised")
                    .font(.title3.weight(.semibold))
                Text(IOSDeviceError.pairingDenied.localizedDescription)
                    .fixedSize(horizontal: false, vertical: true)
            case .locked:
                Label("Unlock your \(device.kindName)", systemImage: "lock")
                    .font(.title3.weight(.semibold))
                Text(IOSDeviceError.locked.localizedDescription + " MacDiskMap checks again every few seconds.")
                    .fixedSize(horizontal: false, vertical: true)
            case .busy:
                Label("The \(device.kindName) refused the connection", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(IOSDeviceError.connectionRefused.localizedDescription)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let message):
                Label("Couldn't read the \(device.kindName)", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(message)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("If this keeps happening, installing libimobiledevice (brew install libimobiledevice ideviceinstaller) gives MacDiskMap a second way to read storage and apps.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            case .unplugged:
                Text("Not connected. Showing the last figures read.")
                    .foregroundStyle(.secondary)
            case .ready, .connecting:
                EmptyView()
            }
            if device.isConnected {
                Button("Try Again") { store.connect(udid) }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct IOSTrustSteps: View {
    let kind: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            step(1, "Unlock the \(kind) with the cable plugged in.")
            step(2, "When **Trust This Computer?** appears, tap **Trust** and enter the passcode.")
            step(3, "No prompt? Open **Finder**, click the \(kind) under **Locations**, and click **Trust** there; then tap **Trust** on the \(kind). On Apple silicon Macs, also click **Allow** if the Mac asks to let the accessory connect.")
            Text("MacDiskMap uses the pairing macOS creates when you tap Trust, and checks again every few seconds.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            Text(LocalizedStringKey(text)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Apps

/// Installed apps with app and data sizes, a storage breakdown and a treemap. User apps can be
/// uninstalled from here (context menu or the footer button), after a confirmation.
struct IOSAppsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var store: IOSDeviceStore
    let udid: String

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", user = "Your Apps", system = "Built-in"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var sortOrder = [KeyPathComparator(\IOSApp.totalBytes, order: .reverse)]
    @State private var selection: Set<IOSApp.ID> = []
    @State private var pendingRemoval: PendingAppRemoval?

    var body: some View {
        let state = store.appsState(udid)
        VStack(spacing: 0) {
            if let removal = store.appRemovals[udid] {
                AppRemovalStrip(progress: removal) { store.dismissRemoval(udid) }
            }
            if let list = state.apps {
                if state.phase != .loaded { statusStrip(state) }
                loadedBody(list, state: state)
            } else {
                statusBody(state)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { load(force: false) }
        .sheet(item: $pendingRemoval) { pending in
            AppRemovalConfirmSheet(pending: pending, warning: uninstallWarning(count: pending.items.count)) {
                pendingRemoval = nil
                selection.subtract(pending.items.map(\.id))
                store.uninstallApps(udid, items: pending.items)
            } onCancel: {
                pendingRemoval = nil
            }
        }
    }

    private var device: IOSDeviceEntry? { store.device(udid) }

    // MARK: Uninstall

    private var canRemove: Bool {
        (device?.isConnected ?? false) && store.appRemovals[udid]?.isRunning != true
    }

    private func uninstallWarning(count: Int) -> String {
        let kind = device?.kindName ?? "iPhone"
        return count == 1
            ? "This uninstalls the app and deletes all its documents and data from the \(kind). It can't be undone."
            : "This uninstalls the apps and deletes all their documents and data from the \(kind). It can't be undone."
    }

    /// Only user-installed apps are ever offered; built-in ones in the selection are skipped.
    private func requestUninstall(_ ids: Set<IOSApp.ID>, from list: [IOSApp]) {
        guard canRemove else { return }
        let picked = list.filter { ids.contains($0.id) }
        let user = picked.filter { $0.kind == .user }
        guard !user.isEmpty else { return }
        pendingRemoval = PendingAppRemoval(
            action: .uninstall,
            items: user.map { AppRemovalItem(id: $0.bundleID, name: $0.name, bytes: $0.totalBytes) },
            skippedSystemApps: picked.count - user.count)
    }
    private var deviceName: String { device?.name ?? "the iPhone" }

    private func load(force: Bool) {
        let udid = self.udid
        Task { @MainActor in store.loadApps(udid, force: force) }
    }

    @ViewBuilder
    private func statusBody(_ state: IOSAppsState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch state.phase {
                case .idle, .loading:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Reading app sizes from \(deviceName)… iOS works them out on request, so this can take a minute.")
                    }
                case .failed(let reason):
                    Text("Couldn't read the apps").font(.title2)
                    Text(reason)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if device?.state == .needsTrust {
                        IOSTrustSteps(kind: device?.kindName ?? "iPhone")
                    }
                    Button("Try Again") { load(force: true) }
                case .loaded:
                    EmptyView()
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private func statusStrip(_ state: IOSAppsState) -> some View {
        HStack(spacing: 8) {
            switch state.phase {
            case .idle, .loading:
                ProgressView().controlSize(.small)
                Text("Refreshing…")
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

    private func rows(_ list: [IOSApp]) -> [IOSApp] {
        let filtered: [IOSApp]
        switch filter {
        case .all: filtered = list
        case .user: filtered = list.filter { $0.kind == .user }
        case .system: filtered = list.filter { $0.kind != .user }
        }
        return filtered.sorted(using: sortOrder)
    }

    @ViewBuilder
    private func loadedBody(_ list: [IOSApp], state: IOSAppsState) -> some View {
        let shown = rows(list)
        // One stack, so the Table can't become a split-view column and collapse the sidebar.
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text([deviceName, device?.osVersion.map { "iOS \($0)" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.title3.weight(.semibold))
                        Text(subtitle(list, state: state))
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
                    .disabled(state.phase.isWorking || !(device?.isConnected ?? false))
                }
                if let report = model.iosStorageReport(udid) {
                    IOSStorageBar(report: report)
                }
            }
            .padding(12)
            .background(.bar)

            if list.isEmpty {
                Text("iOS didn't report any apps.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Same shape as ResultsSplitView: Table is inside its own view, not a direct
                // HSplitView child, so it isn't promoted to a split-view column.
                IOSAppsResultsSplit(apps: shown, selection: $selection, sortOrder: $sortOrder,
                                    canUninstall: canRemove) { ids in
                    requestUninstall(ids, from: shown)
                }
                HStack {
                    Text("Sizes are iOS's own figures (app bundle, and documents & data including caches), the same ones Settings shows. Only apps you installed can be uninstalled.")
                    Spacer()
                    let selectedUser = shown.filter { selection.contains($0.id) && $0.kind == .user }.count
                    Button(selectedUser > 1 ? "Uninstall \(selectedUser) Apps…" : "Uninstall…") {
                        requestUninstall(selection, from: shown)
                    }
                    .controlSize(.small)
                    .disabled(selectedUser == 0 || !canRemove)
                    .help("Uninstall the selected apps you installed, with their documents and data")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.bar)
            }
        }
    }

    private func subtitle(_ list: [IOSApp], state: IOSAppsState) -> String {
        let user = list.filter { $0.kind == .user }.count
        var parts = ["\(list.count) apps (\(user) yours, \(list.count - user) built-in)"]
        if let date = state.loadedAt { parts.append("read \(date.formatted(date: .omitted, time: .shortened))") }
        if let source = state.source { parts.append("via \(source)") }
        return parts.joined(separator: " · ")
    }
}

struct IOSAppsResultsSplit: View {
    let apps: [IOSApp]
    @Binding var selection: Set<IOSApp.ID>
    @Binding var sortOrder: [KeyPathComparator<IOSApp>]
    var canUninstall = false
    var onUninstall: (Set<IOSApp.ID>) -> Void = { _ in }

    var body: some View {
        HSplitView {
            IOSAppsTable(apps: apps, selection: $selection, sortOrder: $sortOrder,
                         canUninstall: canUninstall, onUninstall: onUninstall)
                .frame(minWidth: 380)
            IOSAppsTreemap(apps: apps, selection: $selection)
                .frame(minWidth: 320)
        }
    }
}

private struct IOSAppsTable: View {
    let apps: [IOSApp]
    @Binding var selection: Set<IOSApp.ID>
    @Binding var sortOrder: [KeyPathComparator<IOSApp>]
    let canUninstall: Bool
    let onUninstall: (Set<IOSApp.ID>) -> Void

    var body: some View {
        Table(apps, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { app in
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).lineLimit(1)
                    Text(app.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help([app.bundleID, app.version.map { "Version \($0)" }].compactMap { $0 }.joined(separator: "\n"))
            }
            .width(min: 180, ideal: 260)
            TableColumn("Type", value: \.kindLabel) { app in
                Text(app.kindLabel).foregroundStyle(.secondary)
            }
            .width(min: 50, ideal: 60)
            TableColumn("App", value: \.staticBytes) { app in sizeText(app.staticBytes) }
                .width(min: 60, ideal: 80)
            TableColumn("Documents & Data", value: \.dynamicBytes) { app in sizeText(app.dynamicBytes) }
                .width(min: 80, ideal: 120)
            TableColumn("Total", value: \.totalBytes) { app in
                sizeText(app.totalBytes).fontWeight(.semibold)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: IOSApp.ID.self) { ids in
            let user = apps.filter { ids.contains($0.id) && $0.kind == .user }.count
            if !ids.isEmpty {
                Button(user > 1 ? "Uninstall \(user) Apps…" : "Uninstall…") { onUninstall(ids) }
                    .disabled(user == 0 || !canUninstall)
            }
        }
    }

    private func sizeText(_ bytes: Int64) -> Text {
        Text(SizeFormatter.string(bytes)).monospacedDigit()
    }
}

/// Treemap of apps by total size; click a tile to select the app in the table.
struct IOSAppsTreemap: View {
    let apps: [IOSApp]
    @Binding var selection: Set<IOSApp.ID>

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

    private func tile(_ app: IOSApp, index: Int, rect: LayoutRect) -> some View {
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
        .help("\(app.name)\n\(app.bundleID)\nApp \(SizeFormatter.string(app.staticBytes)) · Documents & Data \(SizeFormatter.string(app.dynamicBytes))")
    }
}
