import Foundation

/// A rectangle in points, with a top-left origin (SwiftUI coordinates).
public struct LayoutRect: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var area: Double { max(0, width) * max(0, height) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= x && px < maxX && py >= y && py < maxY
    }

    public func insetBy(_ d: Double) -> LayoutRect {
        let dx = min(d, width / 2)
        let dy = min(d, height / 2)
        return LayoutRect(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy)
    }
}

/// Squarified treemap layout (Bruls, Huizing, van Wijk, 2000).
///
/// Given non-negative weights, returns one rectangle per weight, in the same order, whose
/// areas are proportional to the weights and which together fill the bounds. Rows are chosen
/// so rectangles stay close to square.
public enum TreemapLayout {
    /// Lays out `weights` inside `bounds`. Weights ≤ 0 (or NaN) get an empty rectangle.
    /// For best aspect ratios, pass weights sorted from largest to smallest.
    public static func squarified(weights: [Double], in bounds: LayoutRect) -> [LayoutRect] {
        var result = Array(repeating: LayoutRect(x: bounds.x, y: bounds.y, width: 0, height: 0), count: weights.count)
        guard !bounds.isEmpty else { return result }

        let positive = weights.indices.filter { weights[$0] > 0 && weights[$0].isFinite }
        let total = positive.reduce(0.0) { $0 + weights[$1] }
        guard total > 0 else { return result }

        let scale = bounds.area / total
        let areas = positive.map { weights[$0] * scale }

        var canvas = bounds
        var start = 0 // index into `positive`/`areas` of the first unplaced item
        while start < areas.count {
            let side = min(canvas.width, canvas.height)
            // Grow the row while the worst aspect ratio improves.
            var end = start + 1
            var best = worstAspect(areas, start, end, side: side)
            while end < areas.count {
                let candidate = worstAspect(areas, start, end + 1, side: side)
                if candidate <= best {
                    best = candidate
                    end += 1
                } else {
                    break
                }
            }
            layoutRow(areas, start, end, canvas: &canvas, positive: positive, result: &result)
            start = end
        }
        return result
    }

    /// Worst (largest) aspect ratio of the items `start..<end` laid out as one row along `side`.
    static func worstAspect(_ areas: [Double], _ start: Int, _ end: Int, side: Double) -> Double {
        guard end > start, side > 0 else { return .infinity }
        var sum = 0.0
        var maxArea = -Double.infinity
        var minArea = Double.infinity
        for i in start..<end {
            let a = areas[i]
            sum += a
            maxArea = max(maxArea, a)
            minArea = min(minArea, a)
        }
        guard sum > 0, minArea > 0 else { return .infinity }
        let sideSquared = side * side
        let sumSquared = sum * sum
        return max(sideSquared * maxArea / sumSquared, sumSquared / (sideSquared * minArea))
    }

    /// Places `start..<end` as one row along the shorter side of `canvas` and shrinks `canvas`.
    static func layoutRow(
        _ areas: [Double], _ start: Int, _ end: Int, canvas: inout LayoutRect,
        positive: [Int], result: inout [LayoutRect]
    ) {
        let rowSum = areas[start..<end].reduce(0, +)
        guard rowSum > 0 else { return }

        if canvas.width >= canvas.height {
            // Row is a vertical strip on the left, items stacked top to bottom.
            let stripWidth = canvas.height > 0 ? rowSum / canvas.height : 0
            var y = canvas.y
            for i in start..<end {
                let h = stripWidth > 0 ? areas[i] / stripWidth : 0
                result[positive[i]] = LayoutRect(x: canvas.x, y: y, width: stripWidth, height: h)
                y += h
            }
            canvas.x += stripWidth
            canvas.width = max(0, canvas.width - stripWidth)
        } else {
            // Row is a horizontal strip on top, items left to right.
            let stripHeight = canvas.width > 0 ? rowSum / canvas.width : 0
            var x = canvas.x
            for i in start..<end {
                let w = stripHeight > 0 ? areas[i] / stripHeight : 0
                result[positive[i]] = LayoutRect(x: x, y: canvas.y, width: w, height: stripHeight)
                x += w
            }
            canvas.y += stripHeight
            canvas.height = max(0, canvas.height - stripHeight)
        }
    }
}

/// One tile of a treemap for the current folder.
public struct TreemapTile: Identifiable, Sendable {
    public var id: String { node.id }
    public let node: FileNode
    public let rect: LayoutRect
}

extension TreemapLayout {
    /// Lays out the children of `folder` (sorted largest first by `mode`) inside `bounds`.
    /// Children with size 0 are left out.
    public static func tiles(forChildrenOf folder: FileNode, mode: SizeMode, in bounds: LayoutRect) -> [TreemapTile] {
        let children = folder.children
            .filter { $0.size(mode) > 0 }
            .sorted { a, b in
                if a.size(mode) != b.size(mode) { return a.size(mode) > b.size(mode) }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        let weights = children.map { Double($0.size(mode)) }
        let rects = squarified(weights: weights, in: bounds)
        return zip(children, rects).map { TreemapTile(node: $0, rect: $1) }
    }

    /// Lays out only the children `include` accepts, sized by `weight` instead of their own size.
    /// Used by the cleanup filter, where a folder that only holds matches is drawn at the size of
    /// the matches inside it.
    public static func tiles(forChildrenOf folder: FileNode, mode: SizeMode, in bounds: LayoutRect,
                             include: (FileNode) -> Bool, weight: (FileNode) -> Int64) -> [TreemapTile] {
        let children = folder.children
            .filter { include($0) && weight($0) > 0 }
            .sorted { a, b in
                if weight(a) != weight(b) { return weight(a) > weight(b) }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        let weights = children.map { Double(weight($0)) }
        let rects = squarified(weights: weights, in: bounds)
        return zip(children, rects).map { TreemapTile(node: $0, rect: $1) }
    }
}
