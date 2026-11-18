import CoreGraphics
import XCTest
@testable import DirStatCore

/// Milestone 12: layout invariants, culling accounting, hit-test round trips, the on-demand
/// rectangle lookup, the "contains" tint and palette stability, on synthetic trees (with zoom
/// roots and tombstoned subtrees). Milestone 10's `TreemapTests` hold the focused unit tests;
/// these are the property-style checks over whole layouts.
final class TreemapInvariantTests: XCTestCase {
    // MARK: Helpers

    typealias Rect = TreemapRect

    /// Checks every layout invariant of an unculled layout of `root` into `width` x `height`:
    /// tiles and folder regions lie inside their parent region, siblings never overlap,
    /// each file's area is proportional to its size, and the tiles cover the view exactly.
    @discardableResult
    static func assertLayoutInvariants(_ tree: FileTree, root: NodeID, width: Int, height: Int,
                                       file: StaticString = #filePath, line: UInt = #line) -> TreemapLayout {
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: root, width: width, height: height, minArea: 0)
        let viewArea = Double(width) * Double(height)
        let rootSize = Double(tree.size[Int(root)])
        XCTAssertFalse(layout.rects.isEmpty, file: file, line: line)

        // Folder regions: inside the view, inside their parent folder's region.
        var folderBox: [UInt32: TreemapBox] = [:]
        for f in layout.folders { folderBox[f.node] = f.box }
        XCTAssertEqual(folderBox[root], layout.bounds, "the root region is the whole view", file: file, line: line)
        let eps = 1e-3
        for f in layout.folders {
            XCTAssertFalse(tree.isTombstoned(f.node), "a detached folder was laid out", file: file, line: line)
            XCTAssertTrue(SelectionModelFree.isInSubtree(f.node, of: root, in: tree), file: file, line: line)
            guard f.node != root else { continue }
            guard let parent = folderBox[tree.parent[Int(f.node)]] else {
                XCTFail("folder \(f.node) has no laid-out parent", file: file, line: line)
                continue
            }
            XCTAssertTrue(inside(f.box, parent, eps), "folder \(f.node) leaves its parent", file: file, line: line)
        }

        // Tiles.
        var areaSum = 0.0
        var bad = 0
        for r in layout.rects {
            areaSum += Double(r.w) * Double(r.h)
            XCTAssertFalse(tree.isTombstoned(r.node), "tile for a detached node", file: file, line: line)
            // A remainder is drawn for its folder; every other tile for a child of one.
            let folder = r.kind == .remainder ? r.node : tree.parent[Int(r.node)]
            guard let box = folderBox[folder] else { bad += 1; continue }
            if !inside(TreemapBox(x: Double(r.x), y: Double(r.y), w: Double(r.w), h: Double(r.h)), box, eps) { bad += 1 }
            if r.kind == .file {
                let expected = Double(tree.size[Int(r.node)]) / rootSize * viewArea
                // Float coordinates: allow a hundredth of a pixel along the tile's perimeter.
                let tol = (Double(r.w) + Double(r.h)) * 0.01 + 1e-6 * expected
                if abs(Double(r.w) * Double(r.h) - expected) > tol { bad += 1 }
            }
        }
        XCTAssertEqual(bad, 0, "tiles outside their parent or with an area not proportional to their size", file: file, line: line)
        XCTAssertEqual(areaSum, viewArea, accuracy: viewArea * 1e-6 + 1, "the tiles fill the view exactly", file: file, line: line)
        XCTAssertEqual(overlaps(layout.rects), 0, "tiles overlap", file: file, line: line)
        return layout
    }

    static func inside(_ a: TreemapBox, _ b: TreemapBox, _ eps: Double) -> Bool {
        a.x >= b.x - eps && a.y >= b.y - eps && a.x + a.w <= b.x + b.w + eps && a.y + a.h <= b.y + b.h + eps
    }

    /// Number of tile pairs that overlap by more than a thousandth of a pixel on both axes
    /// (sweep over x).
    static func overlaps(_ rects: [Rect]) -> Int {
        let idx = rects.indices.sorted { rects[$0].x < rects[$1].x }
        let e: Float = 1e-3
        var count = 0
        for (k, i) in idx.enumerated() {
            let a = rects[i]
            var j = k + 1
            while j < idx.count {
                let b = rects[idx[j]]
                if b.x >= a.x + a.w - e { break }
                if min(a.y + a.h, b.y + b.h) - max(a.y, b.y) > e { count += 1 }
                j += 1
            }
        }
        return count
    }

    static func tree(nodes: Int, seed: UInt64) -> (FileTree, SyntheticTree.Stats) {
        TreemapTests.finalizedTree(nodes: nodes, seed: seed)
    }

    /// Folders that hold at least `minItems` items, largest first.
    static func bigFolders(_ tree: FileTree, minItems: UInt32 = 50, limit: Int = 5) -> [NodeID] {
        let ids = (1 ..< tree.count).filter { tree.isDirectory(NodeID($0)) && tree.itemCount[$0] >= minItems }
        return ids.sorted { tree.size[$0] > tree.size[$1] }.prefix(limit).map { NodeID($0) }
    }

    // MARK: Layout invariants (P2-04)

    func testLayoutInvariantsAtTheScanRoot() {
        for seed: UInt64 in [3, 7, 11] {
            let (tree, _) = Self.tree(nodes: 12_000, seed: seed)
            for (w, h) in [(640, 400), (301, 777), (1200, 90)] {
                Self.assertLayoutInvariants(tree, root: 0, width: w, height: h)
            }
        }
    }

    func testLayoutInvariantsWithAZoomRootOtherThanTheScanRoot() {
        let (tree, _) = Self.tree(nodes: 30_000, seed: 5)
        let zooms = Self.bigFolders(tree)
        XCTAssertGreaterThanOrEqual(zooms.count, 3)
        for z in zooms {
            let layout = Self.assertLayoutInvariants(tree, root: z, width: 513, height: 331)
            XCTAssertEqual(layout.root, z)
            for r in layout.rects { XCTAssertTrue(SelectionModelFree.isInSubtree(r.node, of: z, in: tree)) }
        }
    }

    @MainActor
    func testLayoutInvariantsWithTombstonedSubtrees() async throws {
        let (tree, _) = Self.tree(nodes: 30_000, seed: 9)
        let folders = Self.bigFolders(tree, minItems: 30, limit: 8)
        // Detach a folder, a file and a nested folder (an ancestor first, then a descendant).
        let victims = [folders[0], folders[2]]
        var detached: [NodeID] = []
        for v in victims where tree.isVisible(v) {
            _ = await tree.mutationGate.mutate(tree) { m in m.detach(v) }
            detached.append(v)
        }
        let aFile = try XCTUnwrap((1 ..< tree.count).first { tree.isVisible(NodeID($0)) && !tree.isDirectory(NodeID($0)) && tree.size[$0] > 0 })
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(NodeID(aFile)) }
        detached.append(NodeID(aFile))
        XCTAssertGreaterThanOrEqual(detached.count, 2)

        let full = Self.assertLayoutInvariants(tree, root: 0, width: 700, height: 420)
        for r in full.rects {
            for d in detached { XCTAssertFalse(SelectionModelFree.isInSubtree(r.node, of: d, in: tree), "tile inside a detached subtree") }
        }
        // Zoomed on a folder that still has detached nodes somewhere below it, and on one that
        // contains a detached folder directly.
        let withHoles = folders.filter { f in tree.isVisible(f) && detached.contains { SelectionModelFree.isInSubtree($0, of: f, in: tree) } }
        for z in withHoles.prefix(3) + [folders[1]] where tree.isVisible(z) && tree.size[Int(z)] > 0 {
            Self.assertLayoutInvariants(tree, root: z, width: 480, height: 480)
        }
        // Reattach in reverse order: the layout is exactly the original one again.
        for d in detached.reversed() { _ = await tree.mutationGate.mutate(tree) { m in m.reattach(d) } }
        let (fresh, _) = Self.tree(nodes: 30_000, seed: 9)
        let a = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: 700, height: 420, minArea: 0)
        let b = SquarifiedLayout.layout(tree: fresh, order: fresh.sizeOrder!, root: 0, width: 700, height: 420, minArea: 0)
        XCTAssertEqual(a.rects, b.rects, "detach then reattach restores the layout exactly")
    }

    // MARK: Culling (P2-09)

    /// The drawn rectangle count is bounded by the pixels, and the culled area is drawn as
    /// folded tiles, so there are no holes.
    private func checkCulling(nodes: Int, width: Int, height: Int, minArea: Double = 1) {
        let (tree, _) = Self.tree(nodes: nodes, seed: 42)
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: width, height: height, minArea: minArea)
        let viewArea = Double(width) * Double(height)
        let bound = Int(viewArea / minArea) + 1
        XCTAssertLessThanOrEqual(layout.rects.count, bound, "tile count is bounded by the pixels, not the nodes")
        XCTAssertLessThan(layout.rects.count, tree.count)
        XCTAssertGreaterThan(layout.stats.culledChildren, 0, "\(nodes) nodes in \(width)x\(height) must cull")
        var area = 0.0
        var foldedArea = 0.0
        var foldedTiles = 0
        for r in layout.rects {
            let a = Double(r.w) * Double(r.h)
            area += a
            if r.kind == .culledFolder || r.kind == .remainder { foldedArea += a; foldedTiles += 1 }
        }
        XCTAssertEqual(area, viewArea, accuracy: viewArea * 1e-5 + 1, "culled area is accounted for: no holes")
        XCTAssertGreaterThan(foldedTiles, 0)
        XCTAssertGreaterThan(foldedArea, 0)
        XCTAssertEqual(foldedTiles, layout.stats.culledFolders + layout.stats.remainders)
        XCTAssertEqual(Self.overlaps(layout.rects), 0)
        // Every pixel center resolves to a node (a hole would resolve to nothing).
        let index = TreemapHitIndex(layout: layout)
        var rng = SeededRandom(seed: 17)
        for _ in 0 ..< 20_000 {
            let x = Float(rng.unit() * Double(width)), y = Float(rng.unit() * Double(height))
            XCTAssertNotNil(index.node(x: x, y: y, in: layout), "hole at \(x), \(y)")
        }
    }

    func testCullingAtOneMillionNodes() {
        checkCulling(nodes: 1_000_000, width: 1600, height: 900)
        checkCulling(nodes: 1_000_000, width: 800, height: 500, minArea: 4)
    }

    /// Larger than the others (about 10 s in a debug build); the locked budgets at 5M are checked
    /// again with timings in `TreemapPerfTests`.
    func testCullingAtFiveMillionNodes() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MDS_PERF"] == "1" || ProcessInfo.processInfo.environment["MDS_SLOW"] == "1",
                          "5M-node build: set MDS_PERF=1 (or MDS_SLOW=1) to run")
        checkCulling(nodes: 5_000_000, width: 3000, height: 1600)
    }

    // MARK: Hit testing (P1-18)

    func testEveryTileCenterResolvesToItsNodeAndEveryPointToAnInsideTile() {
        let (tree, _) = Self.tree(nodes: 40_000, seed: 21)
        for minArea in [0.0, 1.0, 9.0] {
            let f = TreemapTests.frame(tree, width: 420, height: 260, minArea: minArea)
            var folded = 0
            for (i, r) in f.layout.rects.enumerated() {
                let hit = f.node(atX: Double(r.x + r.w / 2), y: Double(r.y + r.h / 2))
                XCTAssertEqual(hit, r.node, "center of tile \(i) (\(r.kind)) at minArea \(minArea)")
                if r.kind == .culledFolder || r.kind == .remainder { folded += 1; XCTAssertTrue(tree.isDirectory(r.node)) }
            }
            if minArea >= 9 { XCTAssertGreaterThan(folded, 0) }
            // Any point resolves to the tile that contains it (brute force), which may be a folder.
            var rng = SeededRandom(seed: 3)
            for _ in 0 ..< 3_000 {
                let x = Float(rng.unit() * 420), y = Float(rng.unit() * 260)
                let node = f.node(atX: Double(x), y: Double(y))
                let expected = f.layout.rects.first { $0.contains(x, y) }?.node
                if let expected { XCTAssertEqual(node, expected, "point \(x), \(y)") } else { XCTAssertNotNil(node) }
            }
        }
    }

    func testClickInACulledAreaSelectsTheDeepestDrawnNodeWhichIsAFolder() {
        let (tree, _) = Self.tree(nodes: 40_000, seed: 21)
        let f = TreemapTests.frame(tree, width: 200, height: 120, minArea: 16)
        var checked = 0
        for r in f.layout.rects where r.kind == .culledFolder || r.kind == .remainder {
            // A point inside a folded tile selects a folder that is an ancestor of every file in it.
            let node = f.node(atX: Double(r.x + r.w / 2), y: Double(r.y + r.h / 2))!
            XCTAssertTrue(tree.isDirectory(node))
            XCTAssertFalse(f.layout.rects.contains { $0.kind == .file && $0.node == node })
            checked += 1
        }
        XCTAssertGreaterThan(checked, 20)
    }

    // MARK: On-demand rectangle lookup (P1-18, P2-12)

    func testOnDemandRectangleEqualsTheFullLayoutForEveryDrawnFile() {
        let (tree, _) = Self.tree(nodes: 15_000, seed: 33)
        // Unculled: every file with bytes has a tile, and the lookup returns exactly it.
        let full = TreemapTests.frame(tree, width: 700, height: 450, minArea: 0)
        var files = 0
        for r in full.layout.rects where r.kind == .file {
            let slow = SquarifiedLayout.exactRect(tree: tree, order: full.order, root: 0, width: 700, height: 450, node: r.node)!
            XCTAssertEqual(Float(slow.x), r.x, accuracy: 1e-3)
            XCTAssertEqual(Float(slow.y), r.y, accuracy: 1e-3)
            XCTAssertEqual(Float(slow.w), r.w, accuracy: 1e-3)
            XCTAssertEqual(Float(slow.h), r.h, accuracy: 1e-3)
            files += 1
        }
        XCTAssertGreaterThan(files, 5_000)
        // Folders too: the region of every descended folder.
        for folder in full.layout.folders {
            let b = SquarifiedLayout.exactBox(tree: tree, order: full.order, layout: full.layout, folders: nil, node: folder.node)!
            XCTAssertEqual(b.x, folder.box.x, accuracy: 1e-6)
            XCTAssertEqual(b.w, folder.box.w, accuracy: 1e-6)
        }
        // Zoomed layouts agree with their own lookups.
        let z = Self.bigFolders(tree, minItems: 100, limit: 1)[0]
        let zoomed = TreemapTests.frame(tree, root: z, width: 400, height: 300, minArea: 0)
        for r in zoomed.layout.rects.prefix(2_000) where r.kind == .file {
            let b = SquarifiedLayout.exactBox(tree: tree, order: zoomed.order, layout: zoomed.layout, folders: zoomed.folders, node: r.node)!
            XCTAssertEqual(Float(b.x), r.x, accuracy: 1e-3)
            XCTAssertEqual(Float(b.h), r.h, accuracy: 1e-3)
        }
    }

    func testOnDemandRectangleOfAFileInsideAFoldedTileLiesInsideThatTile() {
        let (tree, _) = Self.tree(nodes: 40_000, seed: 21)
        let f = TreemapTests.frame(tree, width: 240, height: 150, minArea: 9)
        var rng = SeededRandom(seed: 71)
        var checked = 0
        var markers = 0
        var drawnAsTile = 0
        for _ in 0 ..< 4_000 {
            let id = NodeID(1 + rng.below(tree.count - 1))
            guard !tree.isDirectory(id), tree.size[Int(id)] > 0 else { continue }
            guard let out = TreemapSelectionGeometry.outline(of: id, in: f, tree: tree, markerBelow: 3) else { continue }
            XCTAssertEqual(out.node, id)
            let cx = out.box.midX, cy = out.box.midY
            let tile = f.layout.rects.first { $0.contains(Float(cx), Float(cy)) }!
            if tile.kind == .file {
                // Drawn on its own: the rectangle is the tile, and it is big enough not to need a marker.
                drawnAsTile += 1
                XCTAssertEqual(tile.node, id)
                XCTAssertEqual(Float(out.box.w), tile.w, accuracy: 1e-3)
                XCTAssertEqual(out.isMarker, out.box.w < 3 || out.box.h < 3)
            } else {
                // Folded: the exact rectangle sits inside the folded tile that absorbed it.
                XCTAssertTrue(tile.kind == .culledFolder || tile.kind == .remainder)
                let t = TreemapBox(x: Double(tile.x), y: Double(tile.y), w: Double(tile.w), h: Double(tile.h))
                XCTAssertTrue(Self.inside(out.box, t, 1e-3), "file rectangle outside the tile that absorbed it")
                XCTAssertLessThan(out.box.w * out.box.h, 9 + 1e-6, "a folded file is below the culling threshold")
                XCTAssertEqual(f.folds.absorbingTile(of: id, root: 0, tree: tree).map { f.layout.rects[$0].node },
                               f.node(atX: cx, y: cy), "the fold index and the hit test agree on the absorbing tile")
            }
            // Below the threshold the marker ring is used.
            let ring = TreemapSelectionGeometry.outline(of: id, in: f, tree: tree, markerBelow: 3)!
            XCTAssertEqual(ring.isMarker, ring.box.w < 3 || ring.box.h < 3)
            if ring.isMarker { markers += 1 }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1_000)
        XCTAssertGreaterThan(markers, 100, "most files in a 240x150 view are smaller than 3 px")
        XCTAssertGreaterThan(drawnAsTile, 20)
    }

    // MARK: Highlight tint (P1-15)

    /// root: big.dat 100000, dirA (a1.dat 50000 and 30 one-byte .txt files),
    /// dirB (a png and a jpg of 5 bytes), dirC (c.dat 20000).
    private static func foldedTree() -> (FileTree, dirA: NodeID, dirB: NodeID) {
        let t = FileTree(rootName: "root", extensions: ["(no extension)", "dat", "txt", "png", "jpg"], reserveNodes: 128)
        t.beginChildren(of: 0)
        t.appendChild(name: Array("big.dat".utf8), isDirectory: false, size: 100_000, ext: 1, mtime: 0)
        let a = t.appendChild(name: Array("dirA".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        let b = t.appendChild(name: Array("dirB".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        let c = t.appendChild(name: Array("dirC".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        t.endChildren()
        t.beginChildren(of: a)
        t.appendChild(name: Array("a1.dat".utf8), isDirectory: false, size: 50_000, ext: 1, mtime: 0)
        for k in 0 ..< 30 { t.appendChild(name: Array("x\(k).txt".utf8), isDirectory: false, size: 1, ext: 2, mtime: 0) }
        t.endChildren()
        t.beginChildren(of: b)
        t.appendChild(name: Array("p.png".utf8), isDirectory: false, size: 5, ext: 3, mtime: 0)
        t.appendChild(name: Array("q.jpg".utf8), isDirectory: false, size: 5, ext: 4, mtime: 0)
        t.endChildren()
        t.beginChildren(of: c)
        t.appendChild(name: Array("c.dat".utf8), isDirectory: false, size: 20_000, ext: 1, mtime: 0)
        t.endChildren()
        t.rollUp()
        t.finalize()
        return (t, a, b)
    }

    func testAFileFoldedIntoARemainderOrCulledFolderTintsThatTileOnly() {
        let (tree, dirA, dirB) = Self.foldedTree()
        let f = TreemapTests.frame(tree, width: 100, height: 100, minArea: 4)
        let remainder = f.layout.rects.firstIndex { $0.kind == .remainder && $0.node == dirA }
        // dirB (10 bytes) ranks after the other children of the root and falls into the root's
        // remainder together with the folders below the threshold.
        let culled = f.layout.rects.firstIndex { $0.kind == .remainder && $0.node == 0 }
        XCTAssertNotNil(remainder, "the 30 one-byte files fold into dirA's remainder")
        XCTAssertNotNil(culled, "dirB is below the threshold and is folded into the root's remainder")
        XCTAssertEqual(f.folds.absorbingTile(of: dirB, root: 0, tree: tree), culled)
        func tinted(_ name: String) -> [Int] {
            TreemapHighlight.containsTiles(f.layout, folds: f.folds, tree: tree, ext: tree.extensionTable.id(of: name)!) ?? []
        }
        XCTAssertEqual(tinted("txt"), [remainder!])
        XCTAssertEqual(tinted("png"), [culled!])
        XCTAssertEqual(tinted("jpg"), [culled!])
        XCTAssertEqual(tinted("dat"), [], "no folded tile holds a .dat file: only drawn tiles light up")
        // The drawn .dat files are lit directly, and the folded tiles carry no lit fill of their own.
        let lit = TreemapHighlight.matchingTiles(f.layout, ext: tree.extensionTable.id(of: "dat")!, tree: tree)
        XCTAssertEqual(lit.count, 3)
        XCTAssertTrue(lit.allSatisfy { f.layout.rects[$0].kind == .file })
        XCTAssertEqual(TreemapHighlight.matchingTiles(f.layout, ext: tree.extensionTable.id(of: "txt")!, tree: tree), [])
    }

    @MainActor
    func testTheTintFollowsDetachAndReattach() async {
        let (tree, _, dirB) = Self.foldedTree()
        let png = tree.extensionTable.id(of: "png")!
        func tint() -> [Int] {
            let f = TreemapTests.frame(tree, width: 100, height: 100, minArea: 4)
            return TreemapHighlight.containsTiles(f.layout, folds: f.folds, tree: tree, ext: png) ?? []
        }
        XCTAssertEqual(tint().count, 1)
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(dirB) }
        XCTAssertEqual(tint(), [], "a detached folder no longer tints anything")
        _ = await tree.mutationGate.mutate(tree) { m in m.reattach(dirB) }
        XCTAssertEqual(tint().count, 1)
    }

    // MARK: Palette (P1-15, P1-55)

    @MainActor
    func testPaletteIsStableAcrossDetachReattachAndZoom() async throws {
        let (tree, _) = Self.tree(nodes: 20_000, seed: 13)
        let stats = try XCTUnwrap(tree.extensionStats)
        let before = TreemapPalette(tree: tree)
        XCTAssertEqual(TreemapPalette(tree: tree).colors, before.colors, "a given ExtensionStats always gives the same colors")
        let slots = stats.paletteSlot
        let ranked = stats.ranked

        // Detach the folder holding the most bytes of the top extension; the ranking may shift.
        let folder = try XCTUnwrap(Self.bigFolders(tree, minItems: 20, limit: 1).first)
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(folder) }
        XCTAssertEqual(tree.extensionStats?.paletteSlot, slots, "the palette is frozen while the tree is loaded")
        XCTAssertEqual(TreemapPalette(tree: tree).colors, before.colors)
        _ = await tree.mutationGate.mutate(tree) { m in m.reattach(folder) }
        XCTAssertEqual(tree.extensionStats?.paletteSlot, slots)
        XCTAssertEqual(tree.extensionStats?.ranked, ranked)
        XCTAssertEqual(TreemapPalette(tree: tree).colors, before.colors)

        // Zooming changes nothing: the tiles of one extension keep the palette color in every
        // frame, and the frame's tile extension column agrees with the tree.
        for root in [0, Self.bigFolders(tree, minItems: 100, limit: 1)[0]] as [NodeID] {
            let f = TreemapTests.frame(tree, root: root, width: 300, height: 200)
            for r in f.layout.rects where r.kind == .file { XCTAssertEqual(r.ext, tree.ext[Int(r.node)]) }
        }
        // The list uses `slotColor(paletteSlot)`; the treemap uses the same table.
        for e in ranked.prefix(20) {
            XCTAssertEqual(before.color(ext: e), TreemapPalette.slotColor(Int(slots[Int(e)])))
        }
        // The top extensions get distinct colors, everything else shares the "other" gray.
        XCTAssertEqual(Set(ranked.prefix(ExtensionStats.paletteSlotCount).map { before.color(ext: $0) }).count, ExtensionStats.paletteSlotCount)
    }
}
