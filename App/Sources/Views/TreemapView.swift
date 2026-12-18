import SwiftUI
import MacDiskMapKit

/// Categorical palette in the style of the reference pie chart: magenta, teal, blue,
/// orange, cream, red, grey. Shared by the treemap now and the pie chart (M2) later.
enum MacDiskMapPalette {
    static let colors: [Color] = [
        Color(red: 0.85, green: 0.20, blue: 0.60), // magenta
        Color(red: 0.16, green: 0.62, blue: 0.60), // teal
        Color(red: 0.25, green: 0.45, blue: 0.80), // blue
        Color(red: 0.95, green: 0.60, blue: 0.20), // orange
        Color(red: 0.96, green: 0.90, blue: 0.70), // cream
        Color(red: 0.85, green: 0.25, blue: 0.25), // red
        Color(red: 0.60, green: 0.60, blue: 0.62), // grey
    ]

    static func color(at index: Int) -> Color {
        colors[index % colors.count]
    }

    /// Picks black or white text for a tile colour.
    static func labelColor(for index: Int) -> Color {
        // Cream (index 4) is light.
        index % colors.count == 4 ? .black : .white
    }
}

struct TreemapView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: ScanSession
    let focus: FileNode

    @State private var hoveredID: String?
    @Environment(\.safetyClassifier) private var safety

    var body: some View {
        GeometryReader { geometry in
            let bounds = LayoutRect(x: 0, y: 0, width: Double(geometry.size.width), height: Double(geometry.size.height))
            let tiles = TreemapLayout.tiles(forChildrenOf: focus, mode: model.sizeMode, in: bounds)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .windowBackgroundColor)
                if tiles.isEmpty {
                    Text(focus.isDirectory ? "This folder is empty." : "Select a folder to see its treemap.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    TreemapTileView(
                        tile: tile,
                        index: index,
                        isSelected: session.selectedIDs.contains(tile.node.id),
                        isHovered: hoveredID == tile.node.id,
                        total: focus.size(model.sizeMode),
                        mode: model.sizeMode,
                        verdict: safety?.classify(tile.node.url.path)
                    )
                    .frame(width: CGFloat(tile.rect.width), height: CGFloat(tile.rect.height))
                    .offset(x: CGFloat(tile.rect.x), y: CGFloat(tile.rect.y))
                    .onHover { hovering in
                        if hovering {
                            hoveredID = tile.node.id
                        } else if hoveredID == tile.node.id {
                            hoveredID = nil
                        }
                    }
                    .onTapGesture(count: 2) {
                        model.select(tile.node)
                        if tile.node.isDirectory {
                            model.setFocus(tile.node)
                        }
                    }
                    .onTapGesture {
                        model.select(tile.node)
                    }
                    .contextMenu {
                        NodeContextMenu(node: tile.node)
                    }
                }
            }
            .clipped()
        }
        .id(session.treeRevision)
    }
}

private struct TreemapTileView: View {
    let tile: TreemapTile
    let index: Int
    let isSelected: Bool
    let isHovered: Bool
    let total: Int64
    let mode: SizeMode
    var verdict: SafetyVerdict?

    var body: some View {
        let rect = tile.rect.insetBy(1)
        let showsLabel = rect.width > 60 && rect.height > 32
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MacDiskMapPalette.color(at: index))
            if isHovered && !isSelected {
                Rectangle().fill(Color.white.opacity(0.15))
            }
            if let verdict, verdict.level != .unknown, rect.width >= 16, rect.height >= 16 {
                // Centred in the tile, both ways. Large badges shrink on small tiles so they fit.
                SafetyDot(verdict: verdict, size: 13,
                          maxSize: max(13 * CGFloat(SafetyAppearance.defaultBadgeScale),
                                       min(rect.width, rect.height) * 0.45))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            if showsLabel {
                // Drawn above the badge so the name and size stay readable if a centred badge reaches them.
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3) {
                        if tile.node.isDirectory {
                            Image(systemName: "folder.fill")
                                .font(.caption2)
                        }
                        Text(tile.node.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(SizeFormatter.string(tile.node.size(mode)))
                        .font(.caption2)
                        .monospacedDigit()
                }
                .foregroundStyle(MacDiskMapPalette.labelColor(for: index))
                .padding(4)
            }
            if isSelected {
                Rectangle()
                    .strokeBorder(Color.white, lineWidth: 3)
                Rectangle()
                    .strokeBorder(Color.black.opacity(0.6), lineWidth: 1)
                    .padding(3)
            }
        }
        .frame(width: CGFloat(rect.width), height: CGFloat(rect.height))
        .offset(x: CGFloat(rect.x - tile.rect.x), y: CGFloat(rect.y - tile.rect.y))
        .contentShape(Rectangle())
        .help(tooltip)
    }

    private var tooltip: String {
        let size = SizeFormatter.string(tile.node.size(mode))
        let share = total > 0 ? SizeFormatter.percent(Double(tile.node.size(mode)) / Double(total)) : "0%"
        if let verdict, verdict.level != .unknown {
            return "\(tile.node.url.path)\n\(size) (\(share))\n\(verdict.level.title): \(verdict.why)"
        }
        return "\(tile.node.url.path)\n\(size) (\(share))"
    }
}

/// Breadcrumb from the scan root to the treemap's focus folder.
struct BreadcrumbBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: ScanSession
    let focus: FileNode

    var body: some View {
        let chain = focus.pathFromRoot
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    model.focusParent()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .disabled(focus.parent == nil)
                .help("Go up one folder")

                ForEach(Array(chain.enumerated()), id: \.element.id) { index, node in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        model.setFocus(node)
                    } label: {
                        Text(node.name)
                            .fontWeight(node.id == focus.id ? .semibold : .regular)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderless)
                }
                Spacer(minLength: 8)
                Text(SizeFormatter.string(focus.size(model.sizeMode)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .id(session.treeRevision)
    }
}
