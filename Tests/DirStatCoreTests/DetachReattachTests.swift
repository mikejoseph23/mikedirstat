import XCTest
@testable import DirStatCore

/// The counted total an independent walk expects: every visible non-folder node once, a hard
/// link group once (at its full allocated size) when at least one of its links is visible.
func independentTotal(_ tree: FileTree) -> UInt64 {
    var total: UInt64 = 0
    var groups = Set<Int>()
    for i in 1 ..< tree.count where tree.isVisible(NodeID(i)) && !tree.isDirectory(NodeID(i)) {
        if tree.nodeFlags(NodeID(i)).contains(.hardLink), let g = tree.hardLinks.group(of: NodeID(i)) {
            if groups.insert(g).inserted { total += tree.hardLinks.groups[g].allocated }
        } else {
            total += tree.size[i]
        }
    }
    return total
}

/// Milestone 6: detach and reattach (P1-20, P1-28, P2-04).
@MainActor
final class DetachReattachTests: XCTestCase {
    /// After every detach and every undo: ancestor totals, item counts and extension statistics
    /// are right, and each undo restores the exact state from before its detach.
    func testEveryDetachAndUndoKeepsTotalsCountsAndExtensionStatsExact() throws {
        let t = makeRandomTree(seed: 31, folders: 70, files: 300)
        let (s, _) = try runScan(t.root)
        let tree = s.tree
        let paletteBefore = tree.extensionStats!.paletteSlot
        XCTAssertEqual(tree.size[0], independentTotal(tree))
        var rng = SeededRandom(seed: 8)
        var stack: [(id: NodeID, snapshot: TreeSnapshot)] = []

        for step in 0 ..< 30 {
            var id: NodeID
            repeat { id = NodeID(1 + rng.below(tree.count - 1)) } while !tree.isVisible(id)
            let snap = TreeSnapshot(tree)
            let rootBefore = tree.size[0], itemsBefore = Int(tree.itemCount[0])
            let removedItems = tree.isDirectory(id) ? Int(tree.itemCount[Int(id)]) + 1 : 1
            var ancestors: [(id: NodeID, items: UInt32)] = []
            var p = tree.parent[Int(id)]
            while p != FileTree.noParent { ancestors.append((p, tree.itemCount[Int(p)])); p = tree.parent[Int(p)] }

            let e = tree.detach(id)
            stack.append((id, snap))
            XCTAssertEqual(e.node, id)
            XCTAssertEqual(Int64(tree.size[0]) - Int64(rootBefore), e.rootDelta, "step \(step)")
            XCTAssertEqual(tree.size[0], independentTotal(tree), "step \(step): total is every visible file once")
            XCTAssertEqual(Int(tree.itemCount[0]), itemsBefore - removedItems, "step \(step): item count of the root")
            for a in ancestors {
                XCTAssertEqual(tree.itemCount[Int(a.id)], a.items - UInt32(removedItems), "item count of ancestor \(tree.name(a.id))")
            }
            XCTAssertFalse(tree.isVisible(id))
            assertLiveRollUpMatchesFresh(tree)
            assertExtensionStatsMatchFresh(tree)
            XCTAssertEqual(tree.extensionStats!.paletteSlot, paletteBefore, "the palette is frozen")
            XCTAssertEqual(tree.sizeOrder!.order, SizeOrder(tree: tree).order)
            // Owners are what the rule gives over the visible links, for every group.
            assertOwnersFollowTheRule(tree)
        }
        while let (id, snap) = stack.popLast() {
            tree.reattach(id)
            XCTAssertTrue(tree.isVisible(id))
            XCTAssertEqual(TreeSnapshot(tree), snap, "a round trip restores the exact prior state")
            XCTAssertEqual(tree.size[0], independentTotal(tree))
            assertLiveRollUpMatchesFresh(tree)
            assertExtensionStatsMatchFresh(tree)
        }
        XCTAssertEqual(tree.tombstoneCount, 0)
    }

    func assertExtensionStatsMatchFresh(_ tree: FileTree, file: StaticString = #filePath, line: UInt = #line) {
        let fresh = ExtensionStats(tree: tree)
        XCTAssertEqual(tree.extensionStats!.bytes, fresh.bytes, "extension bytes", file: file, line: line)
        XCTAssertEqual(tree.extensionStats!.files, fresh.files, "extension file counts", file: file, line: line)
    }

    func assertOwnersFollowTheRule(_ tree: FileTree, file: StaticString = #filePath, line: UInt = #line) {
        for g in tree.hardLinks.groups {
            let visible = g.links.filter { tree.isVisible($0) }
            guard !visible.isEmpty else { continue }
            let want = visible[HardLinkOwnerRule.owner(amongPaths: visible.map { tree.pathBytes(of: $0) })!]
            XCTAssertEqual(g.owner, want, "owner of the group containing \(tree.path(of: visible[0]))", file: file, line: line)
            for l in visible {
                XCTAssertEqual(tree.size[Int(l)], l == want ? g.allocated : 0, file: file, line: line)
                XCTAssertEqual(tree.nodeFlags(l).contains(.hardLinkOwner), l == want, file: file, line: line)
            }
        }
    }

    /// Detaching a hard link owner moves ownership to a surviving link, the shared bytes stay
    /// counted until the last link goes, and reattaching returns ownership.
    func testDetachingTheOwnerMovesOwnershipAndReattachReturnsIt() throws {
        let t = TempTree()
        t.file("a/x/orig.bin", bytes: 20_000)
        t.hardLink("a/x/orig.bin", "b/link.bin")
        t.hardLink("a/x/orig.bin", "c/link.bin")
        t.hardLink("a/x/orig.bin", "d/z/link.bin")
        t.file("a/other.txt", bytes: 5_000)
        let (s, _) = try runScan(t.root)
        let tree = s.tree
        let links = try ["a/x/orig.bin", "b/link.bin", "c/link.bin", "d/z/link.bin"].map { try XCTUnwrap(tree.node(atPath: t.path($0))) }
        let alloc = tree.hardLinkInfo(links[0])!.allocated
        XCTAssertGreaterThan(alloc, 0)
        XCTAssertEqual(tree.hardLinkInfo(links[0])!.owner, links[0])
        let total = tree.size[0]
        let aDir = try XCTUnwrap(tree.node(atPath: t.path("a")))
        let bDir = try XCTUnwrap(tree.node(atPath: t.path("b")))
        let start = TreeSnapshot(tree)
        var stack: [(NodeID, TreeSnapshot)] = []

        // Detach links in path order: each time the next one takes over.
        for (k, id) in links.dropLast().enumerated() {
            stack.append((id, TreeSnapshot(tree)))
            let e = tree.detach(id)
            XCTAssertEqual(e.ownerChanges.count, 1)
            XCTAssertEqual(e.ownerChanges[0].from, id)
            XCTAssertEqual(e.ownerChanges[0].to, links[k + 1])
            XCTAssertEqual(e.rootDelta, 0, "the shared bytes are still counted by a surviving link")
            XCTAssertEqual(tree.size[0], total)
            let info = tree.hardLinkInfo(links[k + 1])!
            XCTAssertTrue(info.isOwner)
            XCTAssertEqual(info.owner, links[k + 1])
            XCTAssertEqual(info.visibleLinks, 3 - k)
            XCTAssertEqual(info.seenLinks, 4)
            XCTAssertEqual(tree.size[Int(links[k + 1])], alloc)
            assertOwnersFollowTheRule(tree)
            assertLiveRollUpMatchesFresh(tree)
        }
        XCTAssertEqual(tree.size[Int(bDir)], 0, "b lost the bytes it carried")
        // The last link goes: the bytes leave the total.
        stack.append((links[3], TreeSnapshot(tree)))
        let last = tree.detach(links[3])
        XCTAssertEqual(last.rootDelta, -Int64(alloc))
        XCTAssertEqual(tree.size[0], total - alloc)
        XCTAssertEqual(tree.hardLinkInfo(links[3])!.visibleLinks, 0)
        XCTAssertEqual(tree.size[0], independentTotal(tree))

        // Undo in reverse: ownership returns to the smallest path each time.
        while let (id, snap) = stack.popLast() {
            let e = tree.reattach(id)
            if id == links[3] {
                XCTAssertEqual(e.rootDelta, Int64(alloc))
            } else {
                XCTAssertEqual(e.ownerChanges.count, 1)
                XCTAssertEqual(e.ownerChanges[0].to, id, "the reattached link is smaller than the current owner")
                XCTAssertEqual(e.rootDelta, 0)
            }
            assertSnapshotsEqual(TreeSnapshot(tree), snap, "undo")
            assertOwnersFollowTheRule(tree)
        }
        assertSnapshotsEqual(TreeSnapshot(tree), start, "start")
        XCTAssertEqual(tree.hardLinkInfo(links[0])!.owner, links[0])

        // A folder holding the owner, detached and reattached as a whole.
        let otherSize = tree.size[Int(try XCTUnwrap(tree.node(atPath: t.path("a/other.txt"))))]
        tree.detach(aDir)
        XCTAssertEqual(tree.hardLinkInfo(links[1])!.owner, links[1])
        XCTAssertEqual(tree.size[0], total - otherSize, "only a/other.txt leaves; the shared bytes stay with b/link.bin")
        tree.reattach(aDir)
        XCTAssertEqual(tree.hardLinkInfo(links[0])!.owner, links[0])
        assertSnapshotsEqual(TreeSnapshot(tree), start, "start")
    }

    /// Every accessor skips tombstones: child views, sorted views, `sizeOrder`, path lookup,
    /// counts, extension statistics, and the treemap layout (P2-04).
    func testEveryAccessorSkipsTombstones() throws {
        let t = TempTree()
        t.file("keep/a.txt", bytes: 10_000)
        t.file("keep/b.bin", bytes: 20_000)
        t.file("gone/inner/deep/c.jpg", bytes: 30_000)
        t.file("gone/d.jpg", bytes: 40_000)
        t.file("top-gone.png", bytes: 50_000)
        t.file("top-kept.png", bytes: 60_000)
        let (s, _) = try runScan(t.root)
        let tree = s.tree
        let gone = try XCTUnwrap(tree.node(atPath: t.path("gone")))
        let deep = try XCTUnwrap(tree.node(atPath: t.path("gone/inner/deep/c.jpg")))
        let topGone = try XCTUnwrap(tree.node(atPath: t.path("top-gone.png")))
        let jpg = try XCTUnwrap(tree.extensionTable.id(of: "jpg"))
        let png = try XCTUnwrap(tree.extensionTable.id(of: "png"))
        let rawBefore = tree.children(0)
        let kidsBefore = tree.visibleChildren(0).count

        tree.detach(gone)
        tree.detach(topGone)

        XCTAssertTrue(tree.isTombstoned(gone))
        XCTAssertFalse(tree.isVisible(gone))
        XCTAssertFalse(tree.isVisible(deep), "a descendant of a tombstone is invisible")
        XCTAssertEqual(tree.children(0), rawBefore, "the raw block keeps its range (no renumbering)")
        XCTAssertEqual(tree.visibleChildren(0).count, kidsBefore - 2)
        XCTAssertEqual(tree.visibleChildCount(0), kidsBefore - 2)
        XCTAssertFalse(tree.visibleChildren(0).contains(gone))
        for key in ChildSortKey.allCases {
            for asc in [true, false] {
                let v = tree.sortedChildren(of: 0, by: ChildSort(key, ascending: asc))
                XCTAssertFalse(v.contains(gone) || v.contains(topGone), "\(key) \(asc)")
                XCTAssertEqual(v.count, kidsBefore - 2)
            }
        }
        // sizeOrder: tombstones sort last in their group.
        let order = Array(tree.sizeOrder!.sortedChildren(of: 0, in: tree))
        XCTAssertEqual(Set(order.suffix(2)), [gone, topGone])
        XCTAssertEqual(order.first, tree.sortedChildren(of: 0, by: .sizeDescending).first)
        // Lookups and counts.
        XCTAssertNil(tree.node(atPath: t.path("gone")))
        XCTAssertNil(tree.node(atPath: t.path("gone/d.jpg")))
        XCTAssertNil(tree.node(atPath: t.path("gone/inner/deep/c.jpg")))
        XCTAssertNil(tree.node(atPath: t.path("top-gone.png")))
        XCTAssertNotNil(tree.node(atPath: t.path("top-kept.png")))
        XCTAssertEqual(Int(tree.itemCount[0]), 4, "keep, a.txt, b.bin and top-kept.png")
        // Extension statistics: no jpg left, one png.
        XCTAssertEqual(tree.extensionStats!.files[Int(jpg)], 0)
        XCTAssertEqual(tree.extensionStats!.bytes[Int(jpg)], 0)
        XCTAssertEqual(tree.extensionStats!.files[Int(png)], 1)
        XCTAssertFalse(tree.extensionStats!.ranked.contains(jpg))
        // Layout: no tile for a tombstone or anything below it.
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: 800, height: 600)
        XCTAssertFalse(layout.rects.isEmpty)
        for r in layout.rects { XCTAssertTrue(tree.isVisible(r.node), "tile for invisible node \(r.node)") }
        // Reattach brings every view back.
        tree.reattach(topGone)
        tree.reattach(gone)
        XCTAssertEqual(tree.visibleChildren(0).count, kidsBefore)
        XCTAssertNotNil(tree.node(atPath: t.path("gone/inner/deep/c.jpg")))
        XCTAssertEqual(tree.extensionStats!.files[Int(jpg)], 2)
        XCTAssertEqual(tree.sizeOrder!.order, SizeOrder(tree: tree).order)
    }
}
