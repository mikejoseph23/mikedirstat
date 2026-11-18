import Foundation

/// Point-to-node lookup over a finished layout: a uniform grid of cells, each listing the tiles
/// that overlap it. Tiles do not overlap each other, so the first tile containing the point wins.
/// A click in a culled area returns the culled folder or the remainder's parent folder (P1-18).
public struct TreemapHitIndex: Sendable {
    public let cellSize: Int
    let cols: Int
    let rows: Int
    let cellStart: [UInt32]
    let items: [UInt32]

    public init(layout: TreemapLayout, cellSize: Int = 32) {
        self.cellSize = cellSize
        cols = max((layout.width + cellSize - 1) / cellSize, 1)
        rows = max((layout.height + cellSize - 1) / cellSize, 1)
        let cs = Float(cellSize)
        let cols = self.cols, rows = self.rows
        var counts = [UInt32](repeating: 0, count: cols * rows + 1)
        @inline(__always) func span(_ r: TreemapRect) -> (Int, Int, Int, Int)? {
            if r.w <= 0 || r.h <= 0 { return nil }
            let c0 = max(Int(r.x / cs), 0), c1 = min(Int((r.x + r.w) / cs), cols - 1)
            let r0 = max(Int(r.y / cs), 0), r1 = min(Int((r.y + r.h) / cs), rows - 1)
            return c1 >= c0 && r1 >= r0 ? (c0, c1, r0, r1) : nil
        }
        layout.rects.withUnsafeBufferPointer { rects in
            for r in rects {
                guard let (c0, c1, r0, r1) = span(r) else { continue }
                for row in r0 ... r1 { for col in c0 ... c1 { counts[row * cols + col] += 1 } }
            }
        }
        var start = [UInt32](repeating: 0, count: cols * rows + 1)
        var acc: UInt32 = 0
        for i in 0 ..< cols * rows { start[i] = acc; acc += counts[i] }
        start[cols * rows] = acc
        var items = [UInt32](repeating: 0, count: Int(acc))
        var cursor = start
        layout.rects.withUnsafeBufferPointer { rects in
            for (i, r) in rects.enumerated() {
                guard let (c0, c1, r0, r1) = span(r) else { continue }
                for row in r0 ... r1 {
                    for col in c0 ... c1 {
                        let cell = row * cols + col
                        items[Int(cursor[cell])] = UInt32(i)
                        cursor[cell] += 1
                    }
                }
            }
        }
        cellStart = start
        self.items = items
    }

    /// Index of the tile under the point (pixel coordinates, origin top-left), or nil.
    public func tileIndex(x: Float, y: Float, in layout: TreemapLayout) -> Int? {
        let col = Int(x) / cellSize, row = Int(y) / cellSize
        guard x >= 0, y >= 0, col < cols, row < rows else { return nil }
        let cell = row * cols + col
        let range = Int(cellStart[cell]) ..< Int(cellStart[cell + 1])
        for k in range {
            let i = Int(items[k])
            if layout.rects[i].contains(x, y) { return i }
        }
        // Tiles are stored as Float, so adjacent edges can leave a gap of one ulp. Retry with slack.
        let e: Float = 0.01
        for k in range {
            let i = Int(items[k])
            let r = layout.rects[i]
            if x >= r.x - e && x < r.x + r.w + e && y >= r.y - e && y < r.y + r.h + e { return i }
        }
        return nil
    }

    /// Node under the point: the file, the culled folder, or the remainder's folder.
    public func node(x: Float, y: Float, in layout: TreemapLayout) -> NodeID? {
        tileIndex(x: x, y: y, in: layout).map { layout.rects[$0].node }
    }

    public var bytes: Int { cellStart.count * 4 + items.count * 4 }
}
