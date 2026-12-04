import SwiftUI

@main
struct SpaceMapApp: App {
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
            }
        }

        Window("About SpaceMap", id: AboutWindow.id) {
            AboutView()
        }
        .windowResizability(.contentSize)
    }
}

enum AboutWindow {
    static let id = "about"
}

private struct AboutMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About SpaceMap") {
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
