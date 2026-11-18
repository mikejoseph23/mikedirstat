import CoreGraphics
import XCTest
@testable import DirStatCore

/// Production treemap (Milestone 10): layout from any root with tombstones, exact rectangles
/// reusing the layout, selection outlines, the extension highlight and its "contains" tint,
/// hit testing in culled areas, cancellation and the generation gate.
final class TreemapTests: XCTestCase {
    /// A finalized synthetic tree (fresh per test that mutates it).
    static func finalizedTree(nodes: Int = 20_000, seed: UInt64 = 7) -> (FileTree, SyntheticTree.Stats) {
        let (tree, stats) = SyntheticTree.make(nodes: nodes, seed: seed)
        tree.finalize()
        return (tree, stats)
    }

    static let shared: (FileTree, SyntheticTree.Stats) = finalizedTree()

    /// root(0) ─ big(1) ─ a.dat(4) 6000, b.dat(5) 3000, zero.txt(6) 0
    ///         ├ empty(2)  (zero bytes)
    ///         └ c.dat(3) 1000
    static func smallTree() -> FileTree {
        let t = FileTree(rootName: "root", extensions: ["(no extension)", "dat", "txt"], reserveNodes: 64)
        t.beginChildren(of: 0)
        t.appendChild(name: Array("big".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        t.appendChild(name: Array("empty".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        t.appendChild(name: Array("c.dat".utf8), isDirectory: false, size: 1000, ext: 1, mtime: 0)
        t.endChildren()
        t.beginChildren(of: 1)
        t.appendChild(name: Array("a.dat".utf8), isDirectory: false, size: 6000, ext: 1, mtime: 0)
        t.appendChild(name: Array("b.dat".utf8), isDirectory: false, size: 3000, ext: 1, mtime: 0)
        t.appendChild(name: Array("zero.txt".utf8), isDirectory: false, size: 0, ext: 2, mtime: 0)
        t.endChildren()
        t.beginChildren(of: 2)
        t.endChildren()
        t.rollUp()
        t.finalize()
        return t
    }

    static func frame(_ tree: FileTree, root: NodeID = 0, width: Int, height: Int, minArea: Double = 1) -> TreemapFrame {
        let outcome = TreemapPipeline.render(tree: tree, order: tree.sizeOrder, palette: TreemapPalette(tree: tree),
                                             request: TreemapRequest(root: root, width: width, height: height, minArea: minArea))
        guard case .frame(let f) = outcome else { fatalError("no frame: \(outcome)") }
        return f
    }

    // MARK: Layout

    @MainActor
    func testLayoutSkipsTombstonedSubtreesAndStillFillsTheZoomRoot() async throws {
        let (tree, stats) = Self.finalizedTree()
        let zoom = stats.hugeFolders.first.map { tree.parent[Int($0.id)] } ?? 0
        // Detach the largest folder under the zoom root.
        let victim = try XCTUnwrap(tree.sizeOrder!.sortedChildren(of: zoom, in: tree).first { tree.isDirectory($0) })
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(victim) }
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: zoom, width: 640, height: 400, minArea: 0)
        XCTAssertFalse(layout.rects.isEmpty)
        var area = 0.0
        for r in layout.rects {
            XCTAssertFalse(SelectionModelFree.isInSubtree(r.node, of: victim, in: tree), "tile inside the detached subtree")
            XCTAssertTrue(SelectionModelFree.isInSubtree(r.node, of: zoom, in: tree))
            area += Double(r.w) * Double(r.h)
        }
        XCTAssertEqual(area, 640 * 400, accuracy: 1)
    }

    func testCancelledLayoutIsFlagged() {
        let (tree, _) = Self.shared
        let cancel = TreemapCancel()
        cancel.cancel()
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: 800, height: 600, cancel: cancel)
        XCTAssertTrue(layout.wasCancelled)
    }

    func testLayoutOfAZeroByteRootIsEmpty() {
        let tree = Self.smallTree()
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 2, width: 100, height: 100)
        XCTAssertTrue(layout.rects.isEmpty)
    }

    func testFolderAndRemainderRecordsMatchTheTiles() {
        let (tree, _) = Self.shared
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: 400, height: 250, minArea: 4)
        XCTAssertEqual(layout.folders.count, layout.stats.foldersDescended)
        XCTAssertEqual(layout.folders.first?.node, 0)
        XCTAssertEqual(layout.remainders.count, layout.stats.remainders)
        for r in layout.remainders {
            let tile = layout.rects[Int(r.tile)]
            XCTAssertEqual(tile.kind, .remainder)
            XCTAssertEqual(tile.node, r.parent)
            XCTAssertEqual(tree.parent[Int(r.firstChild)], r.parent)
        }
    }

    // MARK: Exact rectangles and outlines (P1-18, P2-12)

    func testExactBoxFromLaidOutAncestorEqualsTheUncachedLookup() {
        let (tree, _) = Self.shared
        let f = Self.frame(tree, width: 1000, height: 600)
        var rng = SeededRandom(seed: 5)
        var checked = 0
        for _ in 0 ..< 600 {
            let id = NodeID(1 + rng.below(tree.count - 1))
            let fast = SquarifiedLayout.exactBox(tree: tree, order: f.order, layout: f.layout, folders: f.folders, node: id)
            let slow = SquarifiedLayout.exactRect(tree: tree, order: f.order, root: 0, width: 1000, height: 600, node: id)
            XCTAssertEqual(fast == nil, slow == nil)
            if let a = fast, let b = slow {
                XCTAssertEqual(a.x, b.x, accuracy: 1e-9)
                XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
                XCTAssertEqual(a.w, b.w, accuracy: 1e-9)
                XCTAssertEqual(a.h, b.h, accuracy: 1e-9)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 300)
        // Drawn file tiles and laid-out folders come back exactly.
        for r in f.layout.rects.prefix(300) where r.kind == .file {
            let b = SquarifiedLayout.exactBox(tree: tree, order: f.order, layout: f.layout, folders: f.folders, node: r.node)!
            XCTAssertEqual(Float(b.x), r.x, accuracy: 1e-3)
            XCTAssertEqual(Float(b.h), r.h, accuracy: 1e-3)
        }
        for folder in f.layout.folders.prefix(100) {
            XCTAssertEqual(SquarifiedLayout.exactBox(tree: tree, order: f.order, layout: f.layout, folders: f.folders, node: folder.node),
                           folder.box)
        }
    }

    func testOutlineRules() {
        let tree = Self.smallTree()
        let f = Self.frame(tree, width: 100, height: 100)
        // A folder outlines its whole region.
        let big = TreemapSelectionGeometry.outline(of: 1, in: f, tree: tree, markerBelow: 3)!
        XCTAssertEqual(big.node, 1)
        XCTAssertEqual(big.box.w * big.box.h, 100 * 100 * 0.9, accuracy: 1e-6)
        XCTAssertFalse(big.isMarker)
        // A file outlines its tile.
        let a = TreemapSelectionGeometry.outline(of: 4, in: f, tree: tree, markerBelow: 3)!
        XCTAssertEqual(a.box.w * a.box.h, 100 * 100 * 0.6, accuracy: 1e-6)
        // Zero-byte items outline their parent's region.
        XCTAssertEqual(TreemapSelectionGeometry.outline(of: 6, in: f, tree: tree, markerBelow: 3)?.node, 1)
        XCTAssertEqual(TreemapSelectionGeometry.outline(of: 2, in: f, tree: tree, markerBelow: 3)?.node, 0)
        // Below the threshold: marker ring.
        XCTAssertTrue(TreemapSelectionGeometry.outline(of: 3, in: f, tree: tree, markerBelow: 50)!.isMarker)
        // Outside the zoom root: nothing.
        let zoomed = Self.frame(tree, root: 1, width: 100, height: 100)
        XCTAssertNil(TreemapSelectionGeometry.outline(of: 3, in: zoomed, tree: tree, markerBelow: 3))
        XCTAssertEqual(TreemapSelectionGeometry.outline(of: 1, in: zoomed, tree: tree, markerBelow: 3)?.box, zoomed.layout.bounds)
    }

    @MainActor
    func testOutlineOfADetachedNodeIsNil() async {
        let tree = Self.smallTree()
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(5) }
        let f = Self.frame(tree, width: 100, height: 100)
        XCTAssertNil(TreemapSelectionGeometry.outline(of: 5, in: f, tree: tree, markerBelow: 3))
        XCTAssertNotNil(TreemapSelectionGeometry.outline(of: 4, in: f, tree: tree, markerBelow: 3))
    }

    // MARK: Hit testing (P1-18)

    func testHitInACulledAreaReturnsTheDeepestDrawnNode() {
        let (tree, _) = Self.shared
        let f = Self.frame(tree, width: 300, height: 200, minArea: 9)
        var culled = 0, remainders = 0
        for r in f.layout.rects where r.w >= 1 && r.h >= 1 {
            let hit = f.node(atX: Double(r.x + r.w / 2), y: Double(r.y + r.h / 2))
            XCTAssertEqual(hit, r.node)
            if r.kind == .culledFolder { culled += 1; XCTAssertTrue(tree.isDirectory(r.node)) }
            if r.kind == .remainder { remainders += 1; XCTAssertTrue(tree.isDirectory(r.node)) }
        }
        XCTAssertGreaterThan(culled + remainders, 0, "the fixture should cull something at 9 px²")
    }

    // MARK: Highlight (P1-15)

    func testMatchingTilesLeaveOutSymlinks() {
        let t = FileTree(rootName: "r", extensions: ["(no extension)", "dat"], reserveNodes: 16)
        t.beginChildren(of: 0)
        t.appendChild(name: Array("a.dat".utf8), isDirectory: false, size: 500, ext: 1, mtime: 0)
        t.appendChild(name: Array("link.dat".utf8), isDirectory: false, size: 500, ext: 1, mtime: 0, flags: .symlink)
        t.endChildren()
        t.rollUp()
        t.finalize()
        let f = Self.frame(t, width: 50, height: 50)
        let tiles = TreemapHighlight.matchingTiles(f.layout, ext: 1, tree: t)
        XCTAssertEqual(tiles.map { f.layout.rects[$0].node }, [1])
    }

    func testContainsTintMatchesABruteForceWalk() {
        let (tree, _) = Self.shared
        let f = Self.frame(tree, width: 320, height: 200, minArea: 6)
        let order = tree.sizeOrder!
        let exts = Array(tree.extensionStats!.ranked.prefix(4))
        // Which extensions does each subtree hold (visible files with bytes)?
        func subtreeHas(_ id: NodeID, _ e: UInt16) -> Bool {
            if tree.isTombstoned(id) { return false }
            if !tree.isDirectory(id) {
                let fl = tree.nodeFlags(id)
                return tree.ext[Int(id)] == e && tree.size[Int(id)] > 0 && !fl.contains(.symlink) && !fl.contains(.special)
            }
            return tree.children(id).contains { subtreeHas(NodeID($0), e) }
        }
        for e in exts {
            var expected = Set<Int>()
            for (i, r) in f.layout.rects.enumerated() {
                switch r.kind {
                case .culledFolder:
                    if subtreeHas(r.node, e) { expected.insert(i) }
                case .remainder:
                    let rem = f.layout.remainders.first { $0.tile == Int32(i) }!
                    let kids = order.sortedChildren(of: rem.parent, in: tree)
                    let start = kids.firstIndex(of: rem.firstChild)!
                    if kids[start...].contains(where: { subtreeHas($0, e) }) { expected.insert(i) }
                default: break
                }
            }
            let got = TreemapHighlight.containsTiles(f.layout, folds: f.folds, tree: tree, ext: e)
            XCTAssertEqual(got.map(Set.init), expected, "extension \(tree.extensions[Int(e)])")
            XCTAssertEqual(got, got?.sorted())
        }
    }

    func testContainsTintIsNilWhenCancelled() {
        let (tree, _) = Self.shared
        let f = Self.frame(tree, width: 320, height: 200, minArea: 6)
        let cancel = TreemapCancel()
        cancel.cancel()
        XCTAssertNil(TreemapHighlight.containsTiles(f.layout, folds: f.folds, tree: tree, ext: 1, cancel: cancel))
    }

    func testSubPixelTileStillLightsOnePixel() {
        var layout = TreemapLayout(rects: [], width: 4, height: 4, root: 0, minArea: 0, stats: LayoutStats())
        // Covers no pixel center (centers are at .5).
        layout.rects = [TreemapRect(x: 1.6, y: 2.6, w: 0.3, h: 0.3, s2x: 0, s1x: 0, s2y: 0, s1y: 0, node: 1, ext: 1, kind: .file)]
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: 16)
        defer { pixels.deallocate() }
        TreemapHighlight.drawOverlay(layout, tiles: [0], into: pixels, fill: 7)
        let lit = (0 ..< 16).filter { pixels[$0] == 7 }
        XCTAssertEqual(lit, [2 * 4 + 1])
    }

    // MARK: Pipeline and the generation gate (P2-02)

    @MainActor
    func testFramesCarryTheGenerationAndGoStaleAfterAMutation() async {
        let tree = Self.smallTree()
        let f = Self.frame(tree, width: 64, height: 64)
        XCTAssertTrue(tree.mutationGate.isCurrent(f.generation))
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(3) }
        XCTAssertFalse(tree.mutationGate.isCurrent(f.generation), "a frame from before the mutation is discarded")
        let g = Self.frame(tree, width: 64, height: 64)
        XCTAssertTrue(tree.mutationGate.isCurrent(g.generation))
        XCTAssertFalse(g.layout.rects.contains { $0.node == 3 })
    }

    func testPipelineOutcomes() {
        let tree = Self.smallTree()
        let palette = TreemapPalette(tree: tree)
        let request = TreemapRequest(root: 0, width: 32, height: 32)
        if case .notFinalized = TreemapPipeline.render(tree: tree, order: nil, palette: palette, request: request) {} else {
            XCTFail("no sizeOrder means not finalized")
        }
        let cancel = TreemapCancel()
        cancel.cancel()
        if case .cancelled = TreemapPipeline.render(tree: tree, order: tree.sizeOrder, palette: palette, request: request, cancel: cancel) {} else {
            XCTFail("a cancelled request returns no frame")
        }
        XCTAssertEqual(tree.mutationGate.activeReaders, 0, "every read is balanced")
        let f = Self.frame(tree, width: 32, height: 32)
        XCTAssertEqual(f.image.width, 32)
        XCTAssertEqual(f.image.height, 32)
    }

    func testRendererUsesTheBackgroundOnlyWhereNoTileIs() {
        let tree = Self.smallTree()
        let bg = SIMD3<Float>(10, 20, 30)
        let request = TreemapRequest(root: 2, width: 8, height: 8, background: bg)  // zero-byte folder: no tiles
        guard case .frame(let f) = TreemapPipeline.render(tree: tree, order: tree.sizeOrder, palette: TreemapPalette(tree: tree), request: request) else {
            return XCTFail("no frame")
        }
        let data = f.image.dataProvider!.data! as Data
        XCTAssertEqual(Array(data.prefix(3)), [10, 20, 30])
    }

    func testPaletteSlotColorsMatchTheTreemapColors() {
        let (tree, _) = Self.shared
        let palette = TreemapPalette(tree: tree)
        let stats = tree.extensionStats!
        for e in stats.ranked.prefix(20) {
            XCTAssertEqual(palette.color(ext: e), TreemapPalette.slotColor(Int(stats.paletteSlot[Int(e)])))
        }
        // The "other" slot is a neutral gray.
        let other = TreemapPalette.slotColor(ExtensionStats.paletteSlotCount)
        XCTAssertEqual(other.x, other.y)
        XCTAssertEqual(other.y, other.z)
    }
}

/// Subtree check without the UI module.
enum SelectionModelFree {
    static func isInSubtree(_ id: NodeID, of ancestor: NodeID, in tree: FileTree) -> Bool {
        var cur = id
        while true {
            if cur == ancestor { return true }
            let p = tree.parent[Int(cur)]
            if p == FileTree.noParent { return false }
            cur = p
        }
    }
}
