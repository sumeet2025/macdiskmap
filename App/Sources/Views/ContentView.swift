import SwiftUI
import QuickLook
import MacDiskMapKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var quickLook = QuickLookController.shared
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            DetailView()
        }
        .navigationSplitViewStyle(.balanced)
        .quickLookPreview($quickLook.url, in: quickLook.items)
        .navigationTitle(navigationTitle)
        .toolbar {
            ToolbarItemGroup {
                if model.detailMode == .browse,
                   let session = model.currentSession, session.result != nil,
                   session.phone == nil, session.iosDeviceID == nil {
                    CleanupFilterMenu(session: session)
                        .id(ObjectIdentifier(session))
                }

                Button {
                    model.chooseFolderAndScan()
                } label: {
                    Label("Scan Folder…", systemImage: "folder")
                }
                .help("Scan a folder (⌘O)")

                if model.isScanning {
                    Button {
                        model.cancelScan()
                    } label: {
                        Label("Cancel", systemImage: "stop.circle")
                    }
                    .help("Stop scanning")
                } else {
                    Button {
                        model.rescan()
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.scanRoot == nil)
                    .help("Scan again (⌘R)")
                }

                Button {
                    model.chooseFoldersToCompare()
                } label: {
                    Label("Compare Folders…", systemImage: "arrow.left.arrow.right")
                }
                .help("Compare two folders, drives or phones (⇧⌘C)")

                Button {
                    model.showDuplicates()
                } label: {
                    Label("Duplicates", systemImage: "doc.on.doc")
                }
                .disabled(!model.canFindDuplicates)
                .help("Find files with identical contents in this scan (⇧⌘D)")

                Button {
                    if let node = model.actionTarget {
                        model.revealInFinder(node)
                    }
                } label: {
                    Label("Reveal in Finder", systemImage: "magnifyingglass")
                }
                .disabled(!model.canRevealInFinder(model.actionTarget))
                .help("Reveal the selected item in Finder")

                if model.detailMode == .browse {
                    Button {
                        model.beginBrowseDeletion()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(model.selectedIDs.isEmpty || model.isScanning || model.phase != .finished || model.browseDeletionRunning || model.isShowingIOS)
                    .help(model.isShowingPhone ? "Permanently delete the selected items from the phone (⌘⌫)" : "Move the selected items to the Vault, where you can put them back (⌘⌫)")
                    .keyboardShortcut(.delete, modifiers: .command)
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.pendingBrowseDeletion != nil }, set: { if !$0 { model.pendingBrowseDeletion = nil } })) {
            if let plan = model.pendingBrowseDeletion {
                DeletionConfirmationSheet(plan: plan,
                                          sourceName: model.currentSession?.displayName ?? "this location",
                                          mode: $model.deletionMode,
                                          retention: model.vault.retention,
                                          verdicts: model.safetyVerdicts(for: plan),
                                          onCancel: { model.cancelBrowseDeletion() },
                                          onConfirm: { model.confirmBrowseDeletion() })
            }
        }
        .sheet(isPresented: $model.showingUnreadablePaths) {
            UnreadablePathsSheet()
                .environmentObject(model)
        }
        .alert("Couldn't delete some items", isPresented: Binding(
            get: { model.deletionErrorAlert != nil },
            set: { if !$0 { model.deletionErrorAlert = nil } }
        )) {
            Button("OK", role: .cancel) { model.deletionErrorAlert = nil }
        } message: {
            Text(model.deletionErrorAlert ?? "")
        }
        .onAppear {
            Task { @MainActor in
                model.refreshVolumes()
                model.android.start()
                model.ios.start()
                model.vault.start()
            }
        }
        .onChange(of: model.detailMode) { _, mode in
            keepSidebarVisibleIfNeeded(mode)
        }
    }

    /// If a Table in the detail is still treated as a split-view column, the system hides the
    /// sidebar as soon as Apps opens. Put it back; the user can hide it afterwards with the toggle.
    private func keepSidebarVisibleIfNeeded(_ mode: DetailMode) {
        switch mode {
        case .androidApps, .androidPhone, .iosApps, .vault, .duplicates:
            columnVisibility = .all
            Task { @MainActor in
                if columnVisibility == .detailOnly {
                    columnVisibility = .all
                }
            }
        default:
            break
        }
    }

    private var navigationTitle: String {
        if let root = model.scanRoot {
            return "MacDiskMap – \(root.path == "/" ? "Startup Disk" : root.lastPathComponent)"
        }
        return "MacDiskMap"
    }
}

struct DetailView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if case .androidApps(let phoneKey) = model.detailMode {
                PhoneAppsView(store: model.android, phoneKey: phoneKey)
            } else if case .androidPhone(let phoneKey) = model.detailMode {
                AndroidPhoneDetailView(store: model.android, phoneKey: phoneKey)
            } else if case .iosApps(let udid) = model.detailMode {
                IOSAppsView(store: model.ios, udid: udid)
            } else if case .iosOverview(let udid) = model.detailMode {
                IOSDeviceOverviewView(store: model.ios, udid: udid)
            } else if case .compare = model.detailMode, let comparison = model.currentComparison {
                CompareView(session: comparison)
            } else if model.detailMode == .vault {
                VaultView(store: model.vault)
            } else if let duplicates = model.currentDuplicates {
                DuplicatesView(store: duplicates)
            } else {
                browseBody
            }
        }
        .overlay(alignment: .bottom) {
            if let undo = model.undoDeletion {
                UndoDeletionBanner(undo: undo)
                    .padding(.bottom, 44)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.undoDeletion)
    }

    @ViewBuilder
    private var browseBody: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .idle:
                WelcomeView()
            case .scanning:
                if let session = model.currentSession, let result = session.result {
                    // Rescan: keep showing the previous result with a progress strip on top.
                    ScanProgressStrip()
                    ScanSummaryHeader()
                    FullDiskAccessBanner(permissionDeniedCount: result.permissionDeniedCount)
                    ResultsSplitView(session: session, root: result.root)
                    StatusBar()
                } else {
                    ZStack {
                        Color(nsColor: .windowBackgroundColor)
                        ScanProgressOverlay()
                    }
                }
            case .cancelled:
                messageView(
                    title: "Scan cancelled",
                    detail: model.scanRoot?.path ?? "",
                    button: "Scan Again"
                )
            case .failed(let reason):
                messageView(title: "Couldn't scan", detail: reason, button: "Try Again")
            case .finished:
                if let session = model.currentSession, let result = session.result {
                    ScanSummaryHeader()
                    if session.phone == nil && session.iosDeviceID == nil {
                        Divider()
                        ReclaimCard(session: session, root: result.root)
                        Divider()
                    }
                    FullDiskAccessBanner(
                        permissionDeniedCount: result.permissionDeniedCount
                    )
                    ResultsSplitView(session: session, root: result.root)
                    StatusBar()
                }
            }
        }
    }

    private func messageView(title: String, detail: String, button: String) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.title2)
            Text(detail)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Button(button) { model.rescan() }
                .disabled(model.scanRoot == nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Outline on the left, treemap on the right.
struct ResultsSplitView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: ScanSession
    let root: FileNode

    var body: some View {
        VStack(spacing: 0) {
            if session.phone == nil && session.iosDeviceID == nil && session.cleanupFilter.isActive {
                CleanupFilterBar(session: session)
                Divider()
            }
            results
        }
        .background {
            if session.phone == nil && session.iosDeviceID == nil {
                CleanupFilterEngineView(session: session, root: root)
                    .id(ObjectIdentifier(session))
            }
        }
    }

    private var results: some View {
        HSplitView {
            OutlineView(session: session, root: root)
                .frame(minWidth: 380)
            VStack(spacing: 0) {
                if let focus = session.focus {
                    BreadcrumbBar(session: session, focus: focus)
                    Divider()
                    TreemapView(session: session, focus: focus)
                    if showsSafety {
                        Divider()
                        SafetyLegend()
                    }
                }
            }
            .frame(minWidth: 320)
        }
        .environment(\.safetyClassifier, showsSafety ? model.safety : nil)
    }

    /// Safety rules describe Mac paths, so phones get no colours.
    private var showsSafety: Bool {
        model.showsSafetyColours && session.phone == nil && session.iosDeviceID == nil
    }
}
