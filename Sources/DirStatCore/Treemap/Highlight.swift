import CoreGraphics
import Foundation

/// Where folded nodes went in one layout: culled folders by node, remainders by parent folder.
/// Used to find the tile that absorbed a node that was not drawn on its own.
public struct TreemapFoldIndex: Sendable {
    let culled: [UInt32: Int32]
    let remainders: [UInt32: TreemapRemainder]

    public init(layout: TreemapLayout) {
        var culled = [UInt32: Int32](minimumCapacity: layout.stats.culledFolders)
        layout.rects.withUnsafeBufferPointer { rects in
            for i in rects.indices where rects[i].kind == .culledFolder { culled[rects[i].node] = Int32(i) }
        }
        var rem = [UInt32: TreemapRemainder](minimumCapacity: layout.remainders.count)
        for r in layout.remainders { rem[r.parent] = r }
        self.culled = culled
        remainders = rem
    }

    /// The tile that absorbed `node` (a culled folder that is `node` or one of its ancestors,
    /// or a remainder holding `node` or one of its ancestors), or nil when `node` was drawn on
    /// its own, lies outside the layout root, or is detached.
    public func absorbingTile(of node: NodeID, root: NodeID, tree: FileTree) -> Int? {
        var r: Int?
        tree.size.withUnsafeBufferPointer { size in
            tree.parent.withUnsafeBufferPointer { parent in
                tree.flags.withUnsafeBufferPointer { flags in
                    r = absorbing(node, root: root, size: size.baseAddress!, parent: parent.baseAddress!, flags: flags.baseAddress!)
                }
            }
        }
        return r
    }

    @inline(__always)
    func absorbing(_ node: UInt32, root: UInt32, size: UnsafePointer<UInt64>, parent: UnsafePointer<UInt32>,
                   flags: UnsafePointer<UInt16>) -> Int? {
        let tomb = NodeFlags.tombstone.rawValue
        var cur = node
        while cur != root {
            if flags[Int(cur)] & tomb != 0 { return nil }
            if let t = culled[cur] { return Int(t) }
            let p = parent[Int(cur)]
            if p == FileTree.noParent { return nil }
            if let r = remainders[p] {
                // Children are ordered by size descending, ties by ascending ID (`SizeOrder`):
                // `cur` is in the remainder when it does not rank before its first child.
                let f = r.firstChild
                let sc = size[Int(cur)], sf = size[Int(f)]
                if sc < sf || (sc == sf && cur >= f) { return Int(r.tile) }
            }
            cur = p
        }
        return nil
    }
}

/// Extension highlight (architecture decisions, "Extension highlight"): drawn file tiles of the
/// extension are lit by an overlay; folded tiles (remainders and culled folders) that contain
/// the extension get a lighter "contains" tint, computed off the main thread afterwards.
/// Overlays are transparent bitmaps drawn over the cached treemap image, so changing the
/// highlight never re-rasterizes cushions.
public enum TreemapHighlight {
    /// Premultiplied white at about 50 percent: drawn tiles of the extension.
    public static let litFill: UInt32 = 0x8080_8080
    /// Premultiplied white at about 22 percent: folded tiles that contain the extension.
    public static let containsFill: UInt32 = 0x3838_3838

    /// Indices of file tiles whose extension matches. With a tree, symlinks and special files
    /// are left out (they are not counted under any extension, P1-53). Culled folders and
    /// remainders carry a representative extension for color only and never match here.
    public static func matchingTiles(_ layout: TreemapLayout, ext: UInt16, tree: FileTree? = nil) -> [Int] {
        var out: [Int] = []
        let excluded = NodeFlags.symlink.rawValue | NodeFlags.special.rawValue
        layout.rects.withUnsafeBufferPointer { rects in
            if let tree {
                tree.flags.withUnsafeBufferPointer { flags in
                    for i in rects.indices where rects[i].ext == ext && rects[i].kind == .file
                        && flags[Int(rects[i].node)] & excluded == 0 { out.append(i) }
                }
            } else {
                for i in rects.indices where rects[i].ext == ext && rects[i].kind == .file { out.append(i) }
            }
        }
        return out
    }

    /// Folded tiles that contain at least one visible file of `ext` with bytes: one parallel
    /// pass over the extension column, walking each match up to the tile that absorbed it.
    /// Sorted, no duplicates. Nil when cancelled.
    public static func containsTiles(_ layout: TreemapLayout, folds: TreemapFoldIndex, tree: FileTree, ext: UInt16,
                                     token: ReadToken? = nil, cancel: TreemapCancel? = nil) -> [Int]? {
        let n = tree.count
        guard n > 0, !folds.culled.isEmpty || !folds.remainders.isEmpty else { return [] }
        let chunks = max(1, min(64, n / 32_768))
        let chunk = (n + chunks - 1) / chunks
        let parts = UnsafeMutableBufferPointer<Set<Int32>>.allocate(capacity: chunks)
        parts.initialize(repeating: [])
        defer { parts.deinitialize(); parts.deallocate() }
        let fileMask = NodeFlags.directory.rawValue | NodeFlags.symlink.rawValue | NodeFlags.special.rawValue
        let root = layout.root
        tree.size.withUnsafeBufferPointer { size in
            tree.parent.withUnsafeBufferPointer { parent in
                tree.flags.withUnsafeBufferPointer { flags in
                    tree.ext.withUnsafeBufferPointer { extCol in
                        let sz = size.baseAddress!, par = parent.baseAddress!, fl = flags.baseAddress!, ex = extCol.baseAddress!
                        parallelFor(chunks) { c in
                            let lo = c * chunk, hi = min(lo + chunk, n)
                            guard lo < hi else { return }
                            var hits = Set<Int32>()
                            var i = lo
                            while i < hi {
                                if i & 0xFFFF == 0, token?.isCancelled == true || cancel?.isCancelled == true { return }
                                if ex[i] == ext && fl[i] & fileMask == 0 && sz[i] > 0,
                                   let t = folds.absorbing(UInt32(i), root: root, size: sz, parent: par, flags: fl) {
                                    hits.insert(Int32(t))
                                }
                                i += 1
                            }
                            parts[c] = hits
                        }
                    }
                }
            }
        }
        if token?.isCancelled == true || cancel?.isCancelled == true { return nil }
        var all = Set<Int32>()
        for p in parts { all.formUnion(p) }
        return all.map(Int.init).sorted()
    }

    /// Clears `pixels` (`layout.width` x `layout.height`) and fills every listed tile with
    /// `fill` (premultiplied RGBA). A tile too small to cover a pixel center still lights the
    /// pixel under its center.
    public static func drawOverlay(_ layout: TreemapLayout, tiles: [Int], into pixels: UnsafeMutablePointer<UInt32>,
                                   fill: UInt32 = litFill) {
        let w = layout.width, h = layout.height
        guard w > 0, h > 0 else { return }
        pixels.update(repeating: 0, count: w * h)
        layout.rects.withUnsafeBufferPointer { rects in
            for i in tiles {
                let r = rects[i]
                var x0 = max(Int((r.x - 0.5).rounded(.up)), 0)
                var x1 = min(Int((r.x + r.w - 0.5).rounded(.up)), w)
                var y0 = max(Int((r.y - 0.5).rounded(.up)), 0)
                var y1 = min(Int((r.y + r.h - 0.5).rounded(.up)), h)
                if x1 <= x0 {
                    x0 = min(max(Int(r.x + r.w / 2), 0), w - 1)
                    x1 = x0 + 1
                }
                if y1 <= y0 {
                    y0 = min(max(Int(r.y + r.h / 2), 0), h - 1)
                    y1 = y0 + 1
                }
                for py in y0 ..< y1 { (pixels + py * w + x0).update(repeating: fill, count: x1 - x0) }
            }
        }
    }

    /// An overlay image (premultiplied RGBA, transparent where no tile is listed).
    public static func makeImage(_ layout: TreemapLayout, tiles: [Int], fill: UInt32) -> CGImage {
        let w = max(layout.width, 1), h = max(layout.height, 1)
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
        if layout.width > 0 && layout.height > 0 {
            drawOverlay(layout, tiles: tiles, into: pixels, fill: fill)
        } else {
            pixels.update(repeating: 0, count: w * h)
        }
        return CPUTreemapRenderer.makeImage(pixels: pixels, width: w, height: h, alpha: true)
    }
}
