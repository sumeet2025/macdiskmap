import SwiftUI
import SpaceMapKit

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: $model.sidebarSelection) {
            Section("Drives") {
                ForEach(model.volumes) { volume in
                    VolumeRow(volume: volume)
                        .tag(SidebarItem.volume(volume.url.path))
                }
            }
            if !model.chosenFolders.isEmpty {
                Section("Folders") {
                    ForEach(model.chosenFolders, id: \.path) { folder in
                        Label {
                            Text(folder.lastPathComponent)
                        } icon: {
                            Image(systemName: "folder")
                        }
                        .help(folder.path)
                        .tag(SidebarItem.folder(folder.path))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    model.chooseFolderAndScan()
                } label: {
                    Label("Scan Folder…", systemImage: "folder.badge.plus")
                }
                Spacer()
                Button {
                    model.refreshVolumes()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh drives")
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .onChange(of: model.sidebarSelection) { _, newValue in
            guard let newValue else { return }
            switch newValue {
            case .volume(let path), .folder(let path):
                let url = URL(fileURLWithPath: path, isDirectory: true)
                if model.scanRoot?.path != url.path || model.phase == .idle {
                    model.scan(url: url)
                }
            }
        }
    }
}

struct VolumeRow: View {
    let volume: VolumeInfo

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: volume.symbolName)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(volume.name)
                    .lineLimit(1)
                if let fraction = volume.usedFraction, let used = volume.usedCapacity, let total = volume.totalCapacity {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(fraction > 0.9 ? .red : .accentColor)
                    Text("\(SizeFormatter.string(used)) used of \(SizeFormatter.string(total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .help(volume.url.path)
    }
}
