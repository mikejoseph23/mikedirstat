import XCTest
@testable import DirStatCore

/// Layout math and store invariants for the Milestone 3 treemap prototype.
final class TreemapSpikeTests: XCTestCase {
    static let fixture: (FileTree, SyntheticTree.Stats, SizeOrder) = {
        let (tree, stats) = SyntheticTree.make(nodes: 20_000, seed: 7)
        return (tree, stats, SizeOrder(tree: tree))
    }()

    func testSynthIsDeterministicAndExact() {
        let (a, _) = SyntheticTree.make(nodes: 5_000, seed: 3)
        let (b, _) = SyntheticTree.make(nodes: 5_000, seed: 3)
        XCTAssertEqual(a.count, 5_000)
        XCTAssertEqual(Array(a.size), Array(b.size))
        XCTAssertEqual(Array(a.nameArena), Array(b.nameArena))
    }

    func testChildBlocksAreContiguousAndTotalsRollUp() {
        let (tree, _, _) = Self.fixture
        var fileBytes: UInt64 = 0
        for i in 0 ..< tree.count {
            if tree.isDirectory(NodeID(i)) {
                var sum: UInt64 = 0
                for c in tree.children(NodeID(i)) {
                    XCTAssertEqual(tree.parent[c], UInt32(i))
                    XCTAssertGreaterThan(c, i)
                    sum += tree.size[c]
                }
                XCTAssertEqual(sum, tree.size[i])
            } else {
                fileBytes += tree.size[i]
            }
        }
        XCTAssertEqual(tree.size[0], fileBytes)
    }

    func testSizeOrderIsSortedPermutationOfEachBlock() {
        let (tree, _, order) = Self.fixture
        let serial = SizeOrder(tree: tree, parallel: false)
        XCTAssertEqual(order.order, serial.order)
        for d in 0 ..< tree.count where tree.isDirectory(NodeID(d)) {
            let kids = order.sortedChildren(of: NodeID(d), in: tree)
            XCTAssertEqual(Set(kids.map(Int.init)), Set(tree.children(NodeID(d))))
            for (a, b) in zip(kids, kids.dropFirst()) {
                XCTAssertTrue(tree.size[Int(a)] > tree.size[Int(b)] || (tree.size[Int(a)] == tree.size[Int(b)] && a < b))
            }
        }
    }

    func testParallelGroupSortMatchesSerialSort() {
        var rng = SeededRandom(seed: 99)
        let n = 100_003
        let sizes = (0 ..< n).map { _ in UInt64(rng.below(5_000)) }  // many ties
        var a = (0 ..< n).map(UInt32.init).shuffled(using: &rng)
        var b = a
        let flags = [UInt16](repeating: 0, count: n)
        sizes.withUnsafeBufferPointer { sz in
            flags.withUnsafeBufferPointer { fl in
                let key = SizeOrder.SortKey(sizes: sz.baseAddress!, flags: fl.baseAddress!)
                a.withUnsafeMutableBufferPointer { SizeOrder.sortGroup($0.baseAddress!, n, key) }
                b.withUnsafeMutableBufferPointer { SizeOrder.sortGroupParallel($0.baseAddress!, n, key, parallel: true) }
            }
        }
        XCTAssertEqual(a, b)
    }

    func testUnculledLayoutCoversTheViewInsideBounds() {
        let (tree, _, order) = Self.fixture
        let layout = SquarifiedLayout.layout(tree: tree, order: order, root: 0, width: 800, height: 500, minArea: 0)
        var area = 0.0
        for r in layout.rects {
            XCTAssertGreaterThanOrEqual(r.x, -1e-3)
            XCTAssertGreaterThanOrEqual(r.y, -1e-3)
            XCTAssertLessThanOrEqual(r.x + r.w, 800 + 1e-2)
            XCTAssertLessThanOrEqual(r.y + r.h, 500 + 1e-2)
            area += Double(r.w) * Double(r.h)
        }
        XCTAssertEqual(area, 800 * 500, accuracy: 1)
        // Every nonzero file is drawn exactly once when nothing is culled.
        let nonzeroFiles = (0 ..< tree.count).filter { !tree.isDirectory(NodeID($0)) && tree.size[$0] > 0 }.count
        XCTAssertEqual(layout.rects.filter { $0.kind == .file }.count, nonzeroFiles)
    }

    func testCulledLayoutStillCoversTheView() {
        let (tree, _, order) = Self.fixture
        let layout = SquarifiedLayout.layout(tree: tree, order: order, root: 0, width: 300, height: 200, minArea: 4)
        let area = layout.rects.reduce(0.0) { $0 + Double($1.w) * Double($1.h) }
        XCTAssertEqual(area, 300 * 200, accuracy: 1)
        XCTAssertGreaterThan(layout.stats.culledChildren, 0)
    }

    func testParallelLayoutMatchesSerial() {
        let (tree, _, order) = Self.fixture
        let a = SquarifiedLayout.layout(tree: tree, order: order, root: 0, width: 1200, height: 700, parallel: false)
        let b = SquarifiedLayout.layout(tree: tree, order: order, root: 0, width: 1200, height: 700, parallel: true)
        XCTAssertEqual(a.rects.count, b.rects.count)
        let key = { (r: TreemapRect) in "\(r.node)/\(r.x)/\(r.y)/\(r.w)/\(r.h)/\(r.s1x)/\(r.s1y)" }
        XCTAssertEqual(Set(a.rects.map(key)), Set(b.rects.map(key)))
    }

    func testExactRectMatchesDrawnTileAndHitTestRoundTrips() {
        let (tree, _, order) = Self.fixture
        let layout = SquarifiedLayout.layout(tree: tree, order: order, root: 0, width: 1000, height: 600)
        let index = TreemapHitIndex(layout: layout)
        for r in layout.rects.prefix(500) {
            if r.kind == .file {
                let e = SquarifiedLayout.exactRect(tree: tree, order: order, root: 0, width: 1000, height: 600, node: r.node)
                XCTAssertNotNil(e)
                XCTAssertEqual(Float(e!.x), r.x, accuracy: 1e-3)
                XCTAssertEqual(Float(e!.w), r.w, accuracy: 1e-3)
            }
            XCTAssertEqual(index.node(x: r.x + r.w / 2, y: r.y + r.h / 2, in: layout), r.node)
        }
    }

    func testZoomedLayoutStaysInsideTheZoomRoot() {
        let (tree, stats, order) = Self.fixture
        let root = stats.hugeFolders.first!.id
        let layout = SquarifiedLayout.layout(tree: tree, order: order, root: root, width: 400, height: 300)
        XCTAssertFalse(layout.rects.isEmpty)
        for r in layout.rects { XCTAssertTrue(r.node == root || tree.parent[Int(r.node)] == root) }
    }
}
