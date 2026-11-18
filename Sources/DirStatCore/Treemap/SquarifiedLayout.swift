import Synchronization

/// A cancel flag for one treemap request. A newer request cancels the older one; the layout
/// checks it at every folder and the rasterizer at every band (P2-02).
public final class TreemapCancel: Sendable {
    private let flag = Atomic<Bool>(false)

    public init() {}

    public func cancel() { flag.store(true, ordering: .releasing) }

    public var isCancelled: Bool { flag.load(ordering: .acquiring) }
}

/// One drawn treemap tile. 40 bytes, laid out to match the Metal shader's `Tile` struct.
///
/// The cushion surface is z = s2x*u^2 + s1x*u + s2y*v^2 + s1y*v in tile-local coordinates
/// (u = x - tile.x, v = y - tile.y), which keeps Float precision on tiny tiles far from the origin.
public struct TreemapRect: Sendable, Equatable {
    public var x: Float
    public var y: Float
    public var w: Float
    public var h: Float
    public var s2x: Float
    public var s1x: Float
    public var s2y: Float
    public var s1y: Float
    /// Node this tile selects: the file, the culled folder, or (for a remainder) the parent folder.
    public var node: UInt32
    /// Extension used for color and highlight.
    public var ext: UInt16
    public var kind: Kind

    public enum Kind: UInt16, Sendable {
        /// A file.
        case file = 0
        /// A folder whose rectangle fell below the threshold; drawn whole, not descended.
        case culledFolder = 1
        /// The tail of a folder's children once the next child fell below the threshold.
        case remainder = 2
        /// An empty or zero-byte folder.
        case emptyFolder = 3
    }

    @inline(__always)
    public func contains(_ px: Float, _ py: Float) -> Bool {
        px >= x && px < x + w && py >= y && py < y + h
    }
}

/// A rectangle in layout pixels (origin top left, y down).
public struct TreemapBox: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var midX: Double { x + w / 2 }
    public var midY: Double { y + h / 2 }
}

/// A folder the layout descended into (not culled), with its rectangle. Kept so an exact
/// rectangle lookup can start from the deepest laid-out ancestor (P2-12).
public struct TreemapFolderRect: Sendable, Equatable {
    public var node: UInt32
    public var box: TreemapBox
}

/// A remainder tile: the tail of `parent`'s size-ordered children from `firstChild` on, drawn
/// as one tile (`tile` indexes `TreemapLayout.rects`).
public struct TreemapRemainder: Sendable, Equatable {
    public var tile: Int32
    public var parent: UInt32
    /// The first (largest) child folded into the remainder.
    public var firstChild: UInt32
}

public struct LayoutStats: Sendable {
    public var files = 0
    public var culledFolders = 0
    public var remainders = 0
    public var emptyFolders = 0
    /// Nodes not drawn individually because they were folded into a remainder or culled folder.
    public var culledChildren = 0
    public var foldersDescended = 0

    mutating func add(_ o: LayoutStats) {
        files += o.files
        culledFolders += o.culledFolders
        remainders += o.remainders
        emptyFolders += o.emptyFolders
        culledChildren += o.culledChildren
        foldersDescended += o.foldersDescended
    }
}

public struct TreemapLayout: Sendable {
    public var rects: [TreemapRect]
    public var width: Int
    public var height: Int
    public var root: NodeID
    public var minArea: Double
    public var stats: LayoutStats
    /// Every folder the layout descended into (the root first), with its rectangle.
    public var folders: [TreemapFolderRect] = []
    /// Every remainder tile, with the first child it absorbed.
    public var remainders: [TreemapRemainder] = []
    /// True when the read token or the cancel flag fired mid-layout; the result is partial and
    /// must be discarded (P2-02).
    public var wasCancelled = false

    /// The whole view.
    public var bounds: TreemapBox { TreemapBox(x: 0, y: 0, w: Double(width), h: Double(height)) }
}

/// Folder rectangles of one layout by node, for exact-rectangle lookups that reuse the
/// layout's per-directory results (P2-12).
public struct TreemapFolderIndex: Sendable {
    private let index: [UInt32: Int32]
    private let folders: [TreemapFolderRect]

    public init(layout: TreemapLayout) {
        folders = layout.folders
        var d = [UInt32: Int32](minimumCapacity: layout.folders.count)
        for (i, f) in layout.folders.enumerated() { d[f.node] = Int32(i) }
        index = d
    }

    /// The rectangle of a folder the layout descended into, or nil (culled, a file, or not drawn).
    public func rect(of node: NodeID) -> TreemapBox? {
        index[node].map { folders[Int($0)].box }
    }

    public var count: Int { folders.count }
}

/// Squarified treemap (Bruls, Huizing, van Wijk) over `FileTree`, child order from `SizeOrder`.
///
/// Production rules (architecture decisions, "Treemap"): culling at 1 px² in backing pixels,
/// child order from `sizeOrder`, tombstoned subtrees skipped (they sort last and have no live
/// size), any folder may be the root (the zoom root), parallel over subtrees below 1/512 of
/// the view with output identical to the serial layout.
public enum SquarifiedLayout {
    /// Lays out the subtree at `root` into a `width` x `height` pixel rectangle.
    ///
    /// Culling: a folder whose rectangle has area below `minArea` px^2 is drawn as one tile, and
    /// once the next child of a folder (children are size-descending) would fall below `minArea`,
    /// all remaining children are drawn as one remainder tile. Work is bounded by pixels, not nodes.
    ///
    /// Parallel mode: the top of the tree is laid out serially until folders get smaller than
    /// 1/512 of the view; those subtrees are then laid out concurrently and their tiles appended
    /// in a fixed order, so the result is identical to the serial layout.
    ///
    /// Cancellation: `token` (the store's mutation gate) and `cancel` (a newer request) are
    /// checked at every folder; a cancelled result has `wasCancelled` set and must be dropped.
    public static func layout(
        tree: FileTree, order: SizeOrder, root: NodeID, width: Int, height: Int,
        minArea: Double = 1.0, cushion: CushionParams = CushionParams(), parallel: Bool = true,
        token: ReadToken? = nil, cancel: TreemapCancel? = nil
    ) -> TreemapLayout {
        var result = TreemapLayout(rects: [], width: width, height: height, root: root, minArea: minArea, stats: LayoutStats())
        guard width > 0, height > 0, Int(root) < tree.count, !tree.isTombstoned(root) else { return result }
        guard tree.size[Int(root)] > 0 || !tree.isDirectory(root) else { return result }
        withContext(tree: tree, order: order) { ctx in
            var engine = Engine(ctx: ctx, minArea: minArea, scale: cushion.scaleFactor)
            engine.token = token
            engine.cancel = cancel
            engine.layoutRoot = root
            if parallel { engine.splitArea = Double(width * height) / 512 }
            engine.place(root, 0, 0, Double(width), Double(height), SIMD4<Double>(repeating: 0), cushion.height)
            let tasks = engine.tasks
            if tasks.isEmpty {
                result.rects = engine.rects
                result.stats = engine.stats
                result.folders = engine.folders
                result.remainders = engine.remainders
                return
            }
            let parts = UnsafeMutableBufferPointer<Engine?>.allocate(capacity: tasks.count)
            parts.initialize(repeating: nil)
            defer { parts.deinitialize(); parts.deallocate() }
            tasks.withUnsafeBufferPointer { tasks in
                parallelFor(tasks.count) { i in
                    let t = tasks[i]
                    var sub = Engine(ctx: ctx, minArea: minArea, scale: cushion.scaleFactor)
                    sub.token = token
                    sub.cancel = cancel
                    sub.place(t.node, t.x, t.y, t.w, t.h, t.surface, t.ridge)
                    parts[i] = sub
                }
            }
            var total = engine.rects.count
            for p in parts { total += p!.rects.count }
            var rects = engine.rects
            rects.reserveCapacity(total)
            var stats = engine.stats
            var folders = engine.folders
            var remainders = engine.remainders
            for p in parts {
                let offset = Int32(rects.count)
                rects.append(contentsOf: p!.rects)
                stats.add(p!.stats)
                folders.append(contentsOf: p!.folders)
                for var r in p!.remainders {
                    r.tile += offset
                    remainders.append(r)
                }
            }
            result.rects = rects
            result.stats = stats
            result.folders = folders
            result.remainders = remainders
        }
        if let token, token.isCancelled { result.wasCancelled = true }
        if let cancel, cancel.isCancelled { result.wasCancelled = true }
        return result
    }

    /// Exact rectangle of `node` when the subtree at `root` fills `width` x `height`, computed by
    /// re-running the squarify step along the path, with no culling (P1-18, P2-12).
    /// Cost is the sum over the path of the target's rank among its siblings.
    public static func exactRect(
        tree: FileTree, order: SizeOrder, root: NodeID, width: Int, height: Int, node: NodeID
    ) -> (x: Double, y: Double, w: Double, h: Double)? {
        let layout = TreemapLayout(rects: [], width: width, height: height, root: root, minArea: 0, stats: LayoutStats())
        return exactBox(tree: tree, order: order, layout: layout, folders: nil, node: node).map { ($0.x, $0.y, $0.w, $0.h) }
    }

    /// Exact rectangle of `node` in `layout` (same root and size), starting from the deepest
    /// ancestor the layout descended into, so only the levels below it are re-squarified
    /// (P2-12). Equal to the uncached lookup. Nil for nodes with no area (zero bytes, or
    /// tombstoned) and for nodes outside the layout's root.
    public static func exactBox(
        tree: FileTree, order: SizeOrder, layout: TreemapLayout, folders: TreemapFolderIndex?, node: NodeID
    ) -> TreemapBox? {
        guard Int(node) < tree.count, let path = tree.path(from: layout.root, to: node) else { return nil }
        var start = 0
        var rect = (x: 0.0, y: 0.0, w: Double(layout.width), h: Double(layout.height))
        if let folders {
            var k = path.count - 1
            while k > 0 {
                if let f = folders.rect(of: path[k]) {
                    start = k
                    rect = (f.x, f.y, f.w, f.h)
                    break
                }
                k -= 1
            }
        }
        var found = true
        if start < path.count - 1 {
            withContext(tree: tree, order: order) { ctx in
                for k in start + 1 ..< path.count {
                    guard let r = childRect(ctx, dir: path[k - 1], rect: rect, target: path[k]) else { found = false; return }
                    rect = r
                }
            }
        }
        guard found, rect.w > 0, rect.h > 0 else { return nil }
        return TreemapBox(x: rect.x, y: rect.y, w: rect.w, h: rect.h)
    }

    // MARK: Internals

    struct Context {
        let size: UnsafePointer<UInt64>
        let order: UnsafePointer<UInt32>
        let first: UnsafePointer<UInt32>
        let count: UnsafePointer<UInt32>
        let flags: UnsafePointer<UInt16>
        let ext: UnsafePointer<UInt16>

        /// Counted size, zero for a tombstone (tombstones sort last in `sizeOrder`, P2-04).
        @inline(__always) func live(_ n: UInt32) -> Double {
            flags[Int(n)] & NodeFlags.tombstone.rawValue != 0 ? 0 : Double(size[Int(n)])
        }
    }

    static func withContext(tree: FileTree, order: SizeOrder, _ body: (Context) -> Void) {
        tree.size.withUnsafeBufferPointer { size in
            order.order.withUnsafeBufferPointer { ord in
                tree.firstChild.withUnsafeBufferPointer { first in
                    tree.childCount.withUnsafeBufferPointer { count in
                        tree.flags.withUnsafeBufferPointer { flags in
                            tree.ext.withUnsafeBufferPointer { ext in
                                body(Context(size: size.baseAddress!, order: ord.baseAddress!, first: first.baseAddress!,
                                             count: count.baseAddress!, flags: flags.baseAddress!, ext: ext.baseAddress!))
                            }
                        }
                    }
                }
            }
        }
    }

    /// Worst aspect ratio of a row whose largest and smallest members are `maxS` and `minS`.
    @inline(__always)
    static func worst(maxS: Double, minS: Double, sum: Double, side: Double, scale: Double) -> Double {
        let thick = sum * scale / side
        let lenMax = maxS * scale / thick
        let lenMin = minS * scale / thick
        return max(max(lenMax / thick, thick / lenMax), max(lenMin / thick, thick / lenMin))
    }

    /// Extension of the largest file found by following the largest child downwards.
    @inline(__always)
    static func representativeExt(_ c: Context, _ node: UInt32) -> UInt16 {
        var n = Int(node)
        while c.flags[n] & FileTree.directoryFlag != 0 {
            if c.count[n] == 0 { return 0 }
            n = Int(c.order[Int(c.first[n])])
        }
        return c.ext[n]
    }

    struct Engine {
        let ctx: Context
        let minArea: Double
        let scale: Double
        var rects: [TreemapRect] = []
        var stats = LayoutStats()
        var folders: [TreemapFolderRect] = []
        var remainders: [TreemapRemainder] = []
        var layoutRoot: UInt32 = .max
        // Unmanaged keeps `Engine` a trivial type: a strong reference in it made the recursive
        // layout about 60% slower (measured, 5M nodes). The caller keeps both objects alive.
        var tokenRef: Unmanaged<ReadToken>?
        var cancelRef: Unmanaged<TreemapCancel>?
        var token: ReadToken? {
            get { tokenRef?.takeUnretainedValue() }
            set { tokenRef = newValue.map { Unmanaged.passUnretained($0) } }
        }
        var cancel: TreemapCancel? {
            get { cancelRef?.takeUnretainedValue() }
            set { cancelRef = newValue.map { Unmanaged.passUnretained($0) } }
        }
        /// Cancellation is checked every 32 folders and latched.
        var checkCounter = 0
        var stopped = false
        /// When > 0, folders at or below this area are deferred into `tasks` instead of descended.
        var splitArea: Double = 0
        var tasks: [Task] = []

        struct Task {
            var node: UInt32
            var x, y, w, h: Double
            var surface: SIMD4<Double>
            var ridge: Double
        }

        init(ctx: Context, minArea: Double, scale: Double) {
            self.ctx = ctx
            self.minArea = minArea
            self.scale = scale
        }

        @inline(__always)
        mutating func emit(_ node: UInt32, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                           _ s: SIMD4<Double>, _ ext: UInt16, _ kind: TreemapRect.Kind) {
            // s = (s2x, s2y, s1x, s1y) in global coordinates; convert the linear terms to tile-local.
            rects.append(TreemapRect(
                x: Float(x), y: Float(y), w: Float(w), h: Float(h),
                s2x: Float(s.x), s1x: Float(s.z + 2 * s.x * x),
                s2y: Float(s.y), s1y: Float(s.w + 2 * s.y * y),
                node: node, ext: ext, kind: kind))
        }

        /// True once the token or the cancel flag fired (checked every 32 calls, then latched).
        @inline(__always)
        mutating func shouldStop() -> Bool {
            if stopped { return true }
            checkCounter &+= 1
            guard checkCounter & 31 == 1 else { return false }
            if let t = tokenRef, t._withUnsafeGuaranteedRef({ $0.isCancelled }) { stopped = true }
            if let c = cancelRef, c._withUnsafeGuaranteedRef({ $0.isCancelled }) { stopped = true }
            return stopped
        }

        mutating func place(_ node: UInt32, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                            _ surface: SIMD4<Double>, _ ridge: Double) {
            let c = ctx
            let n = Int(node)
            if splitArea > 0 && w * h <= splitArea && w * h >= minArea && node != layoutRoot
                && c.flags[n] & FileTree.directoryFlag != 0 && c.count[n] > 0 {
                tasks.append(Task(node: node, x: x, y: y, w: w, h: h, surface: surface, ridge: ridge))
                return
            }
            var s = surface
            // AddRidge (WinDirStat): every node below the layout root, folders and files, adds its
            // own parabolic ridge.
            if w > 0 && h > 0 && node != layoutRoot {
                let wf = 4 * ridge / w
                let hf = 4 * ridge / h
                s.x -= wf
                s.z += wf * (2 * x + w)
                s.y -= hf
                s.w += hf * (2 * y + h)
            }
            if c.flags[n] & FileTree.directoryFlag == 0 {
                stats.files += 1
                emit(node, x, y, w, h, s, c.ext[n], .file)
                return
            }
            let childTotal = Int(c.count[n])
            if childTotal == 0 || c.size[n] == 0 {
                stats.emptyFolders += 1
                emit(node, x, y, w, h, s, 0, .emptyFolder)
                return
            }
            if w * h < minArea {
                stats.culledFolders += 1
                stats.culledChildren += childTotal
                emit(node, x, y, w, h, s, representativeExt(c, node), .culledFolder)
                return
            }
            if shouldStop() { return }
            stats.foldersDescended += 1
            folders.append(TreemapFolderRect(node: node, box: TreemapBox(x: x, y: y, w: w, h: h)))
            let childRidge = ridge * scale
            let base = Int(c.first[n])
            var rx = x, ry = y, rw = w, rh = h
            var remaining = Double(c.size[n])
            var i = 0
            while i < childTotal {
                let ci = c.order[base + i]
                let si = c.live(ci)
                if si <= 0 || rw <= 0 || rh <= 0 || remaining <= 0 { break }
                let scale = rw * rh / remaining
                if si * scale < minArea {
                    stats.remainders += 1
                    stats.culledChildren += childTotal - i
                    remainders.append(TreemapRemainder(tile: Int32(rects.count), parent: node, firstChild: ci))
                    emit(node, rx, ry, rw, rh, s, representativeExt(c, ci), .remainder)
                    break
                }
                let side = min(rw, rh)
                var rowSum = si
                var j = i + 1
                var worstSoFar = SquarifiedLayout.worst(maxS: si, minS: si, sum: si, side: side, scale: scale)
                while j < childTotal {
                    let sj = c.live(c.order[base + j])
                    if sj <= 0 { break }
                    let next = SquarifiedLayout.worst(maxS: si, minS: sj, sum: rowSum + sj, side: side, scale: scale)
                    if next > worstSoFar { break }
                    worstSoFar = next
                    rowSum += sj
                    j += 1
                }
                let thick = rowSum * scale / side
                let vertical = rw >= rh  // the row is a column along the left edge
                var pos = 0.0
                for k in i ..< j {
                    let ck = c.order[base + k]
                    let len = k == j - 1 ? side - pos : Double(c.size[Int(ck)]) * scale / thick
                    if vertical {
                        place(ck, rx, ry + pos, thick, len, s, childRidge)
                    } else {
                        place(ck, rx + pos, ry, len, thick, s, childRidge)
                    }
                    pos += len
                }
                if vertical { rx += thick; rw -= thick } else { ry += thick; rh -= thick }
                remaining -= rowSum
                i = j
            }
        }
    }

    /// Rectangle of `target` (a direct child of `dir`) inside `rect`, without culling.
    static func childRect(_ c: Context, dir: UInt32, rect: (x: Double, y: Double, w: Double, h: Double),
                          target: UInt32) -> (x: Double, y: Double, w: Double, h: Double)? {
        let n = Int(dir)
        let childTotal = Int(c.count[n])
        let base = Int(c.first[n])
        var rx = rect.x, ry = rect.y, rw = rect.w, rh = rect.h
        var remaining = Double(c.size[n])
        var i = 0
        while i < childTotal {
            let si = c.live(c.order[base + i])
            if si <= 0 || rw <= 0 || rh <= 0 || remaining <= 0 { break }
            let scale = rw * rh / remaining
            let side = min(rw, rh)
            var rowSum = si
            var j = i + 1
            var worstSoFar = worst(maxS: si, minS: si, sum: si, side: side, scale: scale)
            while j < childTotal {
                let sj = c.live(c.order[base + j])
                if sj <= 0 { break }
                let next = worst(maxS: si, minS: sj, sum: rowSum + sj, side: side, scale: scale)
                if next > worstSoFar { break }
                worstSoFar = next
                rowSum += sj
                j += 1
            }
            let thick = rowSum * scale / side
            let vertical = rw >= rh
            var pos = 0.0
            for k in i ..< j {
                let ck = c.order[base + k]
                let len = k == j - 1 ? side - pos : Double(c.size[Int(ck)]) * scale / thick
                if ck == target {
                    return vertical ? (rx, ry + pos, thick, len) : (rx + pos, ry, len, thick)
                }
                pos += len
            }
            if vertical { rx += thick; rw -= thick } else { ry += thick; rh -= thick }
            remaining -= rowSum
            i = j
        }
        return nil  // zero-byte child: no area
    }
}
