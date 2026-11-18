import Darwin
import Foundation
import XCTest
@testable import DirStatCore

/// Treemap performance against the locked budgets (P1-58, P2-09, P2-16), at 5M synthetic nodes.
/// Behind `MDS_PERF=1` (CI never sets it); meant for an optimized build on a quiet machine:
///
///     MDS_PERF=1 swift test -c release -Xswiftc -enable-testing --filter TreemapPerfTests
///
/// The same measurements, as tables, come from `swift run -c release mds bench --nodes 5M`.
/// Budgets are the locked values from `architecture-decisions.md`: finalize plus the first render
/// 250 ms, a full or zoom frame 50 ms, a resize settle 50 ms, an outline or a highlight 16 ms
/// for items already laid out, a hit test 1 ms.
final class TreemapPerfTests: XCTestCase {
    static let nodes = 5_000_000
    static let width = 3000, height = 1600

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MDS_PERF"] == "1",
                          "performance assertions run only with MDS_PERF=1 (local runs, never CI)")
    }

    private func ms(_ body: () -> Void) -> Double {
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        body()
        return Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6
    }

    private func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }

    private func report(_ name: String, _ samples: [Double], budget: Double) {
        let m = median(samples), w = samples.max() ?? 0
        print("perf: \(name): median \(String(format: "%.2f", m)) ms, worst \(String(format: "%.2f", w)) ms (budget \(budget) ms)")
    }

    /// Finalize plus the first treemap render must stay within 250 ms (P2-09); full and zoom
    /// frames, the resize settle, the selection outline and the highlight within their budgets.
    func testFiveMillionNodeTreemapBudgets() throws {
        let (tree, stats) = SyntheticTree.make(nodes: Self.nodes, seed: 42)
        XCTAssertGreaterThanOrEqual(stats.nodes, 4_900_000)

        // Finalize plus the first frame, cold, as the app does at the end of a scan.
        var firstFrame: TreemapFrame?
        let total = ms {
            tree.finalize()
            let palette = TreemapPalette(tree: tree)
            if case .frame(let f) = TreemapPipeline.render(tree: tree, order: tree.sizeOrder, palette: palette,
                                                           request: TreemapRequest(root: 0, width: Self.width, height: Self.height)) {
                firstFrame = f
            }
        }
        print("perf: finalize + palette + first frame: \(String(format: "%.1f", total)) ms (budget 250 ms)")
        let first = try XCTUnwrap(firstFrame)
        XCTAssertLessThanOrEqual(total, 250, "finalize + first treemap render at 5M nodes: locked budget 250 ms")
        let palette = TreemapPalette(tree: tree)

        // Full frames (layout + raster + indexes), 12 timed runs after 2 warm-ups.
        func frames(root: NodeID, width: Int, height: Int) -> [Double] {
            var out: [Double] = []
            for i in 0 ..< 14 {
                let t = ms {
                    _ = TreemapPipeline.render(tree: tree, order: tree.sizeOrder, palette: palette,
                                               request: TreemapRequest(root: root, width: width, height: height))
                }
                if i >= 2 { out.append(t) }
            }
            return out
        }
        let full = frames(root: 0, width: Self.width, height: Self.height)
        report("full frame 3000x1600", full, budget: 50)
        XCTAssertLessThanOrEqual(median(full), 50, "full frame: locked budget 50 ms")

        let top = try XCTUnwrap(tree.sizeOrder!.sortedChildren(of: 0, in: tree).first { tree.isDirectory($0) })
        let zoom = frames(root: top, width: Self.width, height: Self.height)
        report("zoom frame (largest top-level folder)", zoom, budget: 50)
        XCTAssertLessThanOrEqual(median(zoom), 50, "zoom frame: locked budget 50 ms")

        var settle: [Double] = []
        for i in 0 ..< 12 { settle.append(contentsOf: frames(root: 0, width: 2400 + (i % 5) * 7, height: 1300 + (i % 3) * 5).prefix(1)) }
        report("resize settle ~2400x1300", settle, budget: 50)
        XCTAssertLessThanOrEqual(median(settle), 50, "resize settle: locked budget 50 ms")

        // Selection outline of items already laid out: the median must stay under 16 ms (the
        // cold lookup of a rank-392k file is its own number, P2-12).
        var rng = SeededRandom(seed: 3)
        var outline: [Double] = []
        for _ in 0 ..< 500 {
            let id = NodeID(1 + rng.below(tree.count - 1))
            outline.append(ms { _ = TreemapSelectionGeometry.outline(of: id, in: first, tree: tree, markerBelow: 6) })
        }
        report("selection outline (500 random nodes)", outline, budget: 16)
        XCTAssertLessThanOrEqual(median(outline), 16)
        XCTAssertLessThanOrEqual(outline.max() ?? 0, 16 * 4, "even the worst outline stays near one frame")

        // Highlight: match tiles and draw the overlay image for the biggest extension.
        let top1 = tree.extensionStats!.ranked.first ?? 0
        var lit: [Double] = []
        for i in 0 ..< 12 {
            let t = ms {
                let tiles = TreemapHighlight.matchingTiles(first.layout, ext: top1, tree: tree)
                _ = TreemapHighlight.makeImage(first.layout, tiles: tiles, fill: TreemapHighlight.litFill)
            }
            if i > 0 { lit.append(t) }
        }
        report("highlight lit tiles", lit, budget: 16)
        XCTAssertLessThanOrEqual(median(lit), 16, "highlight: locked budget 16 ms")
        // The contains tint runs off the main thread and may take longer; it must still be
        // well under a frame budget of a second.
        let folds = first.folds
        let contains = ms { _ = TreemapHighlight.containsTiles(first.layout, folds: folds, tree: tree, ext: top1) }
        print("perf: contains tint (off main): \(String(format: "%.1f", contains)) ms")
        XCTAssertLessThanOrEqual(contains, 250)

        // Hit test: a few hundred thousand lookups, each under a millisecond (it is microseconds).
        var worst = 0.0
        var sum = 0.0
        for _ in 0 ..< 100_000 {
            let x = Double(rng.unit()) * Double(Self.width), y = Double(rng.unit()) * Double(Self.height)
            let t = ms { _ = first.node(atX: x, y: y) }
            worst = max(worst, t)
            sum += t
        }
        print("perf: hit test mean \(String(format: "%.4f", sum / 100_000 * 1000)) us, worst \(String(format: "%.3f", worst)) ms (budget 1 ms)")
        XCTAssertLessThanOrEqual(worst, 1, "hit test: locked budget 1 ms")
    }
}
