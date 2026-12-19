import SwiftUI
import MacDiskMapKit

@main
struct MacDiskMapApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
            }
            CommandGroup(replacing: .newItem) {
                ScanFolderMenuButton(model: model)
            }
            CommandGroup(after: .newItem) {
                Button("Rescan") {
                    model.rescan()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.scanRoot == nil || model.isScanning)
                Button("Compare Folders…") {
                    model.chooseFoldersToCompare()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Delete…") {
                    if let comparison = model.currentComparison {
                        model.beginDeletion(comparison, fromLeft: true)
                    } else {
                        model.beginBrowseDeletion()
                    }
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.currentComparison == nil && (model.selectedIDs.isEmpty || model.phase != .finished || model.isShowingIOS))
            }
            CommandMenu("View") {
                Button("Quick Look") { model.toggleQuickLook() }
                    .keyboardShortcut("y", modifiers: .command)
                    .disabled(!model.canQuickLook && !QuickLookController.shared.isShowing)
                Divider()
                Toggle("Show Disk Images", isOn: $model.showDiskImages)
                Toggle("Show Safety Colours", isOn: $model.showsSafetyColours)
                Divider()
                Picker("Size", selection: $model.sizeMode) {
                    ForEach(SizeMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Find Duplicates") { model.showDuplicates() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(!model.canFindDuplicates)
            }
        }

        Window("About MacDiskMap", id: AboutWindow.id) {
            AboutView()
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
        }
    }
}

enum AboutWindow {
    static let id = "about"
}

private struct AboutMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About MacDiskMap") {
            openWindow(id: AboutWindow.id)
        }
    }
}

private struct ScanFolderMenuButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button("Scan Folder…") {
            model.chooseFolderAndScan()
        }
        .keyboardShortcut("o", modifiers: .command)
    }
}
