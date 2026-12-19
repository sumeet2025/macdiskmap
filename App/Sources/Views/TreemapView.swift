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

    /// The tiles for the children of `focus`. With a cleanup filter on, only matching items and the
    /// folders leading to them are drawn, and a folder that only holds matches is drawn at the size
    /// of the matches inside it.
    static func tiles(of focus: FileNode, mode: SizeMode, in bounds: LayoutRect,
                      filter: CleanupFilterResult?) -> [TreemapTile] {
        guard let filter else { return TreemapLayout.tiles(forChildrenOf: focus, mode: mode, in: bounds) }
        return TreemapLayout.tiles(forChildrenOf: focus, mode: mode, in: bounds,
                                   include: { filter.isVisible($0) },
                                   weight: { filter.displayedSize($0, mode: mode) })
    }

    var body: some View {
        GeometryReader { geometry in
            let bounds = LayoutRect(x: 0, y: 0, width: Double(geometry.size.width), height: Double(geometry.size.height))
            let filter = session.activeCleanupFilter
            let tiles = Self.tiles(of: focus, mode: model.sizeMode, in: bounds, filter: filter)
            let focusTotal = filter?.displayedSize(focus, mode: model.sizeMode) ?? focus.size(model.sizeMode)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .windowBackgroundColor)
                if tiles.isEmpty {
                    Text(filter != nil && focus.isDirectory && !focus.children.isEmpty
                         ? "Nothing here matches the filter."
                         : (focus.isDirectory ? "This folder is empty." : "Select a folder to see its treemap."))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    TreemapTileView(
                        tile: tile,
                        index: index,
                        isSelected: session.selectedIDs.contains(tile.node.id),
                        isHovered: hoveredID == tile.node.id,
                        total: focusTotal,
                        mode: model.sizeMode,
                        verdict: safety?.classify(tile.node.url.path),
                        displayedSize: filter?.displayedSize(tile.node, mode: model.sizeMode)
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
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard model.canQuickLook || QuickLookController.shared.isShowing else { return .ignored }
            model.toggleQuickLook()
            return .handled
        }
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
    /// With a cleanup filter on, the matching bytes this tile stands for.
    var displayedSize: Int64? = nil

    var body: some View {
        let rect = tile.rect.insetBy(1)
        let showsLabel = rect.width > 60 && rect.height > 32
        let size = displayedSize ?? tile.node.size(mode)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MacDiskMapPalette.color(at: index))
            if isHovered && !isSelected {
                Rectangle().fill(Color.white.opacity(0.15))
            }
            if showsLabel {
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
                    Text(SizeFormatter.string(size))
                        .font(.caption2)
                        .monospacedDigit()
                }
                .foregroundStyle(MacDiskMapPalette.labelColor(for: index))
                .padding(4)
            }
            if let verdict, verdict.level != .unknown, rect.width >= 16, rect.height >= 16 {
                // Large badges stay in the corner but shrink on small tiles, so they don't cover the name.
                SafetyDot(verdict: verdict, size: 13,
                          maxSize: max(13 * CGFloat(SafetyAppearance.defaultBadgeScale),
                                       min(rect.width, rect.height) * 0.45))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(2)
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
        let bytes = displayedSize ?? tile.node.size(mode)
        let size = SizeFormatter.string(bytes)
        let share = total > 0 ? SizeFormatter.percent(Double(bytes) / Double(total)) : "0%"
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
