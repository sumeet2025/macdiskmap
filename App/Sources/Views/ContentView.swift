import SwiftUI
import SpaceMapKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            DetailView()
        }
        .navigationTitle(navigationTitle)
        .toolbar {
            ToolbarItemGroup {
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

                Picker("Size", selection: $model.sizeMode) {
                    ForEach(SizeMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .help("Size on disk counts allocated blocks; File Size is the content length.")

                Button {
                    if let node = model.actionTarget {
                        model.revealInFinder(node)
                    }
                } label: {
                    Label("Reveal in Finder", systemImage: "magnifyingglass")
                }
                .disabled(model.root == nil)
                .help("Reveal the selected item in Finder")
            }
        }
        .onAppear {
            model.refreshVolumes()
        }
    }

    private var navigationTitle: String {
        if let root = model.scanRoot {
            return "SpaceMap – \(root.path == "/" ? "Startup Disk" : root.lastPathComponent)"
        }
        return "SpaceMap"
    }
}

struct DetailView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .idle:
                WelcomeView()
            case .scanning:
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    ScanProgressOverlay()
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
                if let result = model.result {
                    FullDiskAccessBanner(
                        permissionDeniedCount: result.permissionDeniedCount
                    )
                    ResultsSplitView(root: result.root)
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
    let root: FileNode

    var body: some View {
        HSplitView {
            OutlineView(root: root)
                .frame(minWidth: 380)
            VStack(spacing: 0) {
                if let focus = model.focus {
                    BreadcrumbBar(focus: focus)
                    Divider()
                    TreemapView(focus: focus)
                }
            }
            .frame(minWidth: 320)
        }
    }
}
