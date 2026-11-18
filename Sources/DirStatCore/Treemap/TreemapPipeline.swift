import CoreGraphics
import Dispatch
import Synchronization

/// What to draw: the subtree at `root` into `width` x `height` backing pixels.
public struct TreemapRequest: Sendable, Equatable {
    public var root: NodeID
    public var width: Int
    public var height: Int
    /// Culling threshold in square backing pixels (locked at 1, 4 is the slow-machine fallback).
    public var minArea: Double
    /// RGB 0...255 for pixels no tile covers (follows the appearance).
    public var background: SIMD3<Float>
    public var parallel: Bool
    /// Treemap lighting intensity (the Settings slider): scales the cushions' ridge height.
    /// 1 is WinDirStat's look, 0 is flat tiles. See `CushionParams.withLighting(_:)`.
    public var lighting: Double

    public init(root: NodeID, width: Int, height: Int, minArea: Double = 1.0,
                background: SIMD3<Float> = TreemapPalette.background, parallel: Bool = true, lighting: Double = 1) {
        self.root = root
        self.width = width
        self.height = height
        self.minArea = minArea
        self.background = background
        self.parallel = parallel
        self.lighting = lighting
    }
}

/// One finished treemap: the layout, its rasterized image, and the indexes overlays and hit
/// testing need. Immutable. Valid while `generation` is the store's current generation.
public final class TreemapFrame: @unchecked Sendable {
    public let request: TreemapRequest
    public let layout: TreemapLayout
    public let image: CGImage
    public let hitIndex: TreemapHitIndex
    public let folders: TreemapFolderIndex
    /// The `sizeOrder` the layout used (unchanged while `generation` is current).
    public let order: SizeOrder
    /// The store's mutation generation the frame was built from (P2-02).
    public let generation: UInt64
    public let timing: Timing

    public struct Timing: Sendable {
        public var layout = 0.0
        public var raster = 0.0
        public var index = 0.0
        public var total: Double { layout + raster + index }
    }

    init(request: TreemapRequest, layout: TreemapLayout, image: CGImage, hitIndex: TreemapHitIndex,
         folders: TreemapFolderIndex, order: SizeOrder, generation: UInt64, timing: Timing) {
        self.request = request
        self.layout = layout
        self.image = image
        self.hitIndex = hitIndex
        self.folders = folders
        self.order = order
        self.generation = generation
        self.timing = timing
    }

    /// The deepest node actually drawn under the point (layout pixels, origin top left): the
    /// file, a culled folder, or the folder of a remainder (P1-18).
    public func node(atX x: Double, y: Double) -> NodeID? {
        hitIndex.node(x: Float(x), y: Float(y), in: layout)
    }

    /// The tile under the point.
    public func tile(atX x: Double, y: Double) -> TreemapRect? {
        hitIndex.tileIndex(x: Float(x), y: Float(y), in: layout).map { layout.rects[$0] }
    }

    /// Folded-tile lookups for the "contains" tint, built on first use (off the main thread).
    public var folds: TreemapFoldIndex {
        foldCache.withLock { cached in
            if let f = cached { return f }
            let f = TreemapFoldIndex(layout: layout)
            cached = f
            return f
        }
    }

    private let foldCache = Mutex<TreemapFoldIndex?>(nil)
}

/// Why no frame came back.
public enum TreemapRenderOutcome: Sendable {
    case frame(TreemapFrame)
    /// A newer request or a pending mutation cancelled this one.
    case cancelled
    /// A mutation is pending or running: retry after it (P2-02).
    case gateClosed
    /// The tree has no `sizeOrder` yet (not finalized): the treemap is drawn only after finalize.
    case notFinalized
}

/// The production treemap path, used by the app and by `mds render` / `mds bench`: squarified
/// layout from the zoom root with 1 px² culling, parallel layout, Core Graphics cushion raster
/// in parallel bands into a zero-copy `CGImage`, and the hit and folder indexes. Runs off the
/// main thread under a read token of the store's mutation gate (P2-02).
public enum TreemapPipeline {
    /// Renders `request`. Call off the main thread. `order` is the tree's `sizeOrder`, captured
    /// on the main actor together with the request.
    public static func render(tree: FileTree, order: SizeOrder?, palette: TreemapPalette, request: TreemapRequest,
                              cushion: CushionParams = CushionParams(), cancel: TreemapCancel? = nil) -> TreemapRenderOutcome {
        guard let order else { return .notFinalized }
        guard let token = tree.mutationGate.beginRead() else { return .gateClosed }
        defer { tree.mutationGate.endRead(token) }
        return render(tree: tree, order: order, palette: palette, request: request, cushion: cushion, token: token, cancel: cancel)
    }

    /// The same, under a read token the caller holds.
    public static func render(tree: FileTree, order: SizeOrder, palette: TreemapPalette, request: TreemapRequest,
                              cushion: CushionParams = CushionParams(), token: ReadToken?, cancel: TreemapCancel?) -> TreemapRenderOutcome {
        func stopped() -> Bool { token?.isCancelled == true || cancel?.isCancelled == true }
        let cushion = cushion.withLighting(request.lighting)
        var timing = TreemapFrame.Timing()
        let t0 = DispatchTime.now().uptimeNanoseconds
        let layout = SquarifiedLayout.layout(
            tree: tree, order: order, root: request.root, width: request.width, height: request.height,
            minArea: request.minArea, cushion: cushion, parallel: request.parallel, token: token, cancel: cancel)
        if layout.wasCancelled || stopped() { return .cancelled }
        let t1 = DispatchTime.now().uptimeNanoseconds
        let (image, _) = CPUTreemapRenderer().render(layout, palette: palette, cushion: cushion,
                                                     background: request.background, cancel: cancel)
        if stopped() { return .cancelled }
        let t2 = DispatchTime.now().uptimeNanoseconds
        let hit = TreemapHitIndex(layout: layout)
        let folders = TreemapFolderIndex(layout: layout)
        let t3 = DispatchTime.now().uptimeNanoseconds
        timing.layout = Double(t1 - t0) / 1e6
        timing.raster = Double(t2 - t1) / 1e6
        timing.index = Double(t3 - t2) / 1e6
        return .frame(TreemapFrame(request: request, layout: layout, image: image, hitIndex: hit, folders: folders,
                                   order: order, generation: token?.generation ?? tree.mutationGate.generation, timing: timing))
    }
}

/// Where the selection is drawn (P1-18, P2-12).
public struct TreemapOutline: Sendable, Equatable {
    /// The node whose region is outlined: the selection, or for a zero-byte item the nearest
    /// ancestor with bytes.
    public var node: NodeID
    /// Its exact rectangle in layout pixels.
    public var box: TreemapBox
    /// True when the rectangle is too small to see; a minimum-size marker ring is drawn instead.
    public var isMarker: Bool
}

public enum TreemapSelectionGeometry {
    /// The outline for `node` in `frame`: its exact rectangle, computed from the deepest
    /// laid-out ancestor, so a file drawn as a tile gets exactly that tile and a selected
    /// folder its whole region. Zero-byte items outline their parent's region. Below
    /// `markerBelow` pixels on either side, `isMarker` is set. Nil for detached nodes and nodes
    /// outside the frame's root. Call on the main actor, or off it under a read token.
    public static func outline(of node: NodeID, in frame: TreemapFrame, tree: FileTree, markerBelow: Double) -> TreemapOutline? {
        let layout = frame.layout
        guard Int(node) < tree.count, layout.width > 0, layout.height > 0, tree.isVisible(node) else { return nil }
        var target = node
        while tree.size[Int(target)] == 0 && target != layout.root {
            let p = tree.parent[Int(target)]
            if p == FileTree.noParent { return nil }
            target = p
        }
        if tree.size[Int(target)] == 0 { return nil }  // the root itself has no bytes
        guard let box = SquarifiedLayout.exactBox(tree: tree, order: frame.order, layout: layout,
                                                  folders: frame.folders, node: target) else { return nil }
        return TreemapOutline(node: target, box: box, isMarker: box.w < markerBelow || box.h < markerBelow)
    }
}
