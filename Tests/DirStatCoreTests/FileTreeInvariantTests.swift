import Darwin
import XCTest
@testable import DirStatCore

/// A reproducible random directory tree on disk for store tests: folders attached to random
/// earlier folders, files with random sizes, names that exercise the sorts, a few hard links,
/// and varied modification times.
func makeRandomTree(seed: UInt64 = 7, folders: Int = 150, files: Int = 500) -> TempTree {
    let t = TempTree()
    var rng = SeededRandom(seed: seed)
    var dirs = [""]
    for i in 0 ..< folders {
        let parent = dirs[rng.below(dirs.count)]
        let depth = parent.isEmpty ? 0 : parent.split(separator: "/").count
        if depth >= 6 { continue }
        let name = "dir\(rng.below(30))-\(i)"
        let rel = parent.isEmpty ? name : parent + "/" + name
        t.dir(rel)
        dirs.append(rel)
    }
    t.dir("empty-one")
    t.dir("empty-two")
    let exts = ["txt", "TXT", "bin", "jpg", "", "tar.gz", "md"]
    for i in 0 ..< files {
        let d = dirs[rng.below(dirs.count)]
        let ext = exts[rng.below(exts.count)]
        let name = "f\(rng.below(60))-\(i)" + (ext.isEmpty ? "" : "." + ext)
        t.file(d.isEmpty ? name : d + "/" + name, bytes: rng.below(8) == 0 ? 0 : 1 + rng.below(60_000))
    }
    // Equal sizes everywhere, so tie breaks matter.
    for i in 0 ..< 12 { t.file("ties/t\(i).dat", bytes: 5_000) }
    // Hard link groups across folders.
    for g in 0 ..< 4 {
        t.file("links/g\(g)/orig.bin", bytes: 7_000 * (g + 1))
        for k in 0 ..< 2 + g % 2 {
            let d = dirs[rng.below(dirs.count)]
            t.hardLink("links/g\(g)/orig.bin", (d.isEmpty ? "" : d + "/") + "hl\(g)-\(k).bin")
        }
    }
    // Distinct modification times.
    let e = FileManager.default.enumerator(atPath: t.root)!
    var stamp = 1_600_000_000
    while let rel = e.nextObject() as? String {
        stamp += 1 + rng.below(100_000)
        var times = [timeval(tv_sec: stamp, tv_usec: 0), timeval(tv_sec: stamp, tv_usec: 0)]
        utimes(t.path(rel), &times)
    }
    return t
}

/// Milestone 6: store invariants (P1-01, P1-02, P1-03, P2-01).
@MainActor
final class FileTreeInvariantTests: XCTestCase {
    /// While a scan merges: IDs never change after append, child blocks are contiguous and never
    /// move (no renumbering), directory states and pending counters are exact, the counter reaches
    /// zero exactly when the scan is done, and the live roll-up equals a fresh one at every step.
    func testInvariantsHoldAfterEveryMergeStep() throws {
        let t = makeRandomTree()
        var o = testOptions()
        o.workerCount = 4
        o.openHook = { rel in
            // Exercise every merge branch: inaccessible, cloud-only and vanished folders.
            let leaf = rel.split(separator: "/").last.map(String.init) ?? rel
            if leaf.hasSuffix("-3") { return EACCES }
            if leaf.hasSuffix("-7") { return EDEADLK }
            if leaf.hasSuffix("-11") { return ENOENT }
            return 0
        }
        let s = try ScanSession(path: t.root, options: o)
        s.start()
        let tree = s.tree
        var prev: (count: Int, parent: [UInt32], nameOffset: [UInt32], nameLength: [UInt8], ext: [UInt16],
                   first: [UInt32], childCount: [UInt32]) = (0, [], [], [], [], [], [])
        var steps = 0
        var sawIncomplete = false
        while true {
            let rep = s.drain(budget: 0)
            steps += 1
            let n = tree.count
            // IDs and listed child blocks never change.
            XCTAssertGreaterThanOrEqual(n, prev.count)
            for i in 0 ..< prev.count {
                XCTAssertEqual(tree.parent[i], prev.parent[i], "parent of \(i) changed")
                XCTAssertEqual(tree.nameOffset[i], prev.nameOffset[i])
                XCTAssertEqual(tree.nameLength[i], prev.nameLength[i])
                XCTAssertEqual(tree.ext[i], prev.ext[i])
                if prev.childCount[i] > 0 {
                    XCTAssertEqual(tree.firstChild[i], prev.first[i], "a listed child block never moves")
                    XCTAssertEqual(tree.childCount[i], prev.childCount[i])
                }
            }
            prev = (n, Array(tree.parent), Array(tree.nameOffset), Array(tree.nameLength), Array(tree.ext),
                    Array(tree.firstChild), Array(tree.childCount))

            // Child blocks tile 1..<n exactly once, each child points at its block's owner, and
            // each block is contiguous.
            var covered = [Bool](repeating: false, count: n)
            var listedChildren = 0
            for d in 0 ..< n where tree.isDirectory(NodeID(d)) && tree.childCount[d] > 0 {
                let r = tree.children(NodeID(d))
                XCTAssertEqual(r.count, Int(tree.childCount[d]))
                for c in r {
                    XCTAssertFalse(covered[c], "node \(c) is in two child blocks")
                    covered[c] = true
                    XCTAssertEqual(tree.parent[c], NodeID(d))
                }
                listedChildren += r.count
            }
            XCTAssertEqual(listedChildren, n - 1, "every node except the root is in exactly one block")
            XCTAssertFalse(covered[0])

            // Directory states and pending counters, from a fresh count of unlisted folders below.
            var below = [Int](repeating: 0, count: n)
            var i = n - 1
            while i > 0 {
                let p = Int(tree.parent[i])
                if tree.isDirectory(NodeID(i)) {
                    below[p] += below[i] + (tree.nodeFlags(NodeID(i)).contains(.listed) ? 0 : 1)
                }
                i -= 1
            }
            for d in 0 ..< n where tree.isDirectory(NodeID(d)) {
                let id = NodeID(d)
                let f = tree.nodeFlags(id)
                if !f.contains(.listed) {
                    XCTAssertEqual(tree.directoryState(id), .pending)
                    XCTAssertEqual(tree.childCount[d], 0)
                    XCTAssertEqual(tree.pendingDescendants(id), 0)
                } else {
                    XCTAssertEqual(tree.pendingDescendants(id), below[d], "pending counter of \(tree.path(of: id))")
                    XCTAssertEqual(f.contains(.complete), below[d] == 0, "complete exactly when nothing below is pending")
                }
            }
            assertLiveRollUpMatchesFresh(tree)
            // The scan is done exactly when the root's counter reaches zero.
            XCTAssertEqual(rep.ended, tree.isScanComplete)
            XCTAssertEqual(tree.isScanComplete, tree.nodeFlags(0).contains(.listed) && below[0] == 0)
            sawIncomplete = sawIncomplete || below[0] > 0
            if rep.ended { break }
            XCTAssertLessThan(steps, 20_000)
            if rep.batches == 0 { usleep(100) }
        }
        XCTAssertTrue(sawIncomplete, "the scan took more than one merge step")
        XCTAssertGreaterThan(steps, 20)
        let r = s.finalize()
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(tree.pendingDescendants(0), 0)
        XCTAssertGreaterThan(r.inaccessiblePermissions + r.cloudOnlyFolders + r.changedDuringScan, 0, "the failure branches ran")
        // Nothing moved at finalize either.
        XCTAssertEqual(tree.count, prev.count)
        for i in 0 ..< prev.count { XCTAssertEqual(tree.parent[i], prev.parent[i]) }
        XCTAssertEqual(tree.size[0], r.totalAllocated)
    }

    /// Builder level: IDs are handed out in append order and children of a later folder can be
    /// appended before an earlier one's, each as one contiguous block.
    func testBuilderAssignsStableIDsAndContiguousBlocks() {
        let tree = FileTree(rootName: "/r", extensions: [""], reserveNodes: 64)
        tree.beginChildren(of: 0)
        let a = tree.appendChild(name: Array("a".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1)
        let b = tree.appendChild(name: Array("b".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1)
        tree.endChildren()
        XCTAssertEqual([a, b], [1, 2])
        // b's block first, then a's.
        tree.beginChildren(of: b)
        let b1 = tree.appendChild(name: Array("b1".utf8), isDirectory: false, size: 10, ext: 0, mtime: 1)
        let b2 = tree.appendChild(name: Array("b2".utf8), isDirectory: false, size: 20, ext: 0, mtime: 1)
        tree.endChildren()
        tree.beginChildren(of: a)
        let a1 = tree.appendChild(name: Array("a1".utf8), isDirectory: false, size: 30, ext: 0, mtime: 1)
        tree.endChildren()
        XCTAssertEqual([b1, b2, a1], [3, 4, 5])
        XCTAssertEqual(tree.children(b), 3 ..< 5)
        XCTAssertEqual(tree.children(a), 5 ..< 6)
        let names = (0 ..< tree.count).map { tree.name(NodeID($0)) }
        tree.rollUp()
        tree.finalize()  // rolling up and finalizing never renumber
        XCTAssertEqual((0 ..< tree.count).map { tree.name(NodeID($0)) }, names)
        XCTAssertEqual(tree.size[0], 60)
    }

    // MARK: Paths

    func testPathReconstructionRoundTripsForEveryNode() throws {
        let t = makeRandomTree(seed: 21, folders: 60, files: 200)
        let (s, _) = try runScan(t.root)
        let tree = s.tree
        XCTAssertEqual(tree.path(of: 0), t.root)
        for i in 0 ..< tree.count {
            let id = NodeID(i)
            let p = tree.path(of: id)
            XCTAssertEqual(tree.node(atPath: p), id, p)
            XCTAssertEqual(String(decoding: tree.pathBytes(of: id), as: UTF8.self), p)
            XCTAssertEqual(access(p, F_OK), 0, "\(p) exists on disk")
            if tree.isDirectory(id) && i > 0 { XCTAssertEqual(tree.node(atPath: p + "/"), id, "a trailing slash is ignored") }
            // The chain from the root: ancestors in order, ending at the node.
            let chain = try XCTUnwrap(tree.path(from: 0, to: id))
            XCTAssertEqual(chain.first, 0)
            XCTAssertEqual(chain.last, id)
            for (a, b) in zip(chain, chain.dropFirst()) { XCTAssertEqual(tree.parent[Int(b)], a) }
        }
        XCTAssertNil(tree.node(atPath: t.root + "/does-not-exist"))
        XCTAssertNil(tree.node(atPath: "/somewhere/else"))
        // A root of "/" has no doubled slash.
        let top = FileTree(rootName: "/", extensions: [""], reserveNodes: 8)
        top.beginChildren(of: 0)
        let child = top.appendChild(name: Array("usr".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1)
        top.endChildren()
        XCTAssertEqual(top.path(of: child), "/usr")
        XCTAssertEqual(top.node(atPath: "/usr"), child)
    }

    // MARK: Sorted child views (P2-01)

    func testSortedViewsInEveryOrderMatchAnIndependentSort() throws {
        let t = makeRandomTree(seed: 5, folders: 80, files: 400)
        let (s, _) = try runScan(t.root)
        let tree = s.tree
        var checked = 0
        for d in 0 ..< tree.count where tree.isDirectory(NodeID(d)) && tree.childCount[d] > 1 {
            let id = NodeID(d)
            let kids = tree.visibleChildren(id)
            for key in ChildSortKey.allCases {
                for asc in [true, false] {
                    let got = tree.sortedChildren(of: id, by: ChildSort(key, ascending: asc))
                    XCTAssertEqual(Set(got), Set(kids))
                    XCTAssertEqual(got.count, kids.count)
                    switch key {
                    case .size: XCTAssertEqual(got, kids.sorted { order(tree.allocatedSize($0), tree.allocatedSize($1), $0, $1, asc) })
                    case .itemCount: XCTAssertEqual(got, kids.sorted { order(tree.itemCount[Int($0)], tree.itemCount[Int($1)], $0, $1, asc) })
                    case .modified: XCTAssertEqual(got, kids.sorted { order(tree.mtime[Int($0)], tree.mtime[Int($1)], $0, $1, asc) })
                    case .name:
                        for (a, b) in zip(got, got.dropFirst()) {
                            let c = FileTree.compareNames(tree.nameBytes(a), tree.nameBytes(b))
                            XCTAssertTrue(asc ? c <= 0 : c >= 0, "\(tree.name(a)) before \(tree.name(b))")
                            if c == 0 { XCTAssertLessThan(a, b) }
                        }
                    }
                }
            }
            // The default view is size descending, and name order reverses exactly.
            XCTAssertEqual(tree.sortedChildren(of: id), tree.sortedChildren(of: id, by: .sizeDescending))
            checked += 1
        }
        XCTAssertGreaterThan(checked, 20)
    }

    private func order<K: Comparable>(_ a: K, _ b: K, _ ia: NodeID, _ ib: NodeID, _ asc: Bool) -> Bool {
        if a != b { return asc ? a < b : a > b }
        return ia < ib
    }

    /// Hand-checked Finder-like order, both directions, through the store: case-insensitive,
    /// digit runs by value, ties by raw bytes.
    func testNameOrderIsNaturalAndCaseInsensitive() {
        let names = ["file10", "File2", "file1", "a01", "A1", "b", "B", "file02"]
        let tree = FileTree(rootName: "/r", extensions: [""], reserveNodes: 32)
        tree.beginChildren(of: 0)
        for n in names { tree.appendChild(name: Array(n.utf8), isDirectory: false, size: 1, ext: 0, mtime: 1) }
        tree.endChildren()
        tree.rollUp()
        let asc = tree.sortedChildren(of: 0, by: ChildSort(.name, ascending: true)).map { tree.name($0) }
        XCTAssertEqual(asc, ["A1", "a01", "B", "b", "file1", "File2", "file02", "file10"])
        XCTAssertEqual(tree.sortedChildren(of: 0, by: ChildSort(.name, ascending: false)).map { tree.name($0) }, asc.reversed())
    }

    // MARK: sizeOrder (P2-01)

    /// `sizeOrder` equals a sort of every sibling group (size descending, ties by ascending ID),
    /// including a group above the parallel sort threshold.
    func testSizeOrderMatchesASortOfEverySiblingGroup() throws {
        let (synthetic, _) = SyntheticTree.make(nodes: 300_000, seed: 17)
        synthetic.finalize()
        assertSizeOrderMatchesSort(synthetic)

        let big = FileTree(rootName: "/big", extensions: [""], reserveNodes: 100_000)
        var rng = SeededRandom(seed: 3)
        big.beginChildren(of: 0)
        let sub = big.appendChild(name: Array("sub".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1)
        for i in 0 ..< 70_000 {
            big.appendChild(name: Array("f\(i)".utf8), isDirectory: false, size: UInt64(rng.below(500)), ext: 0, mtime: 1)
        }
        big.endChildren()
        big.beginChildren(of: sub)
        for i in 0 ..< 10 { big.appendChild(name: Array("s\(i)".utf8), isDirectory: false, size: 7, ext: 0, mtime: 1) }
        big.endChildren()
        big.rollUp()
        big.finalize()
        XCTAssertGreaterThan(big.childCount[0], UInt32(SizeOrder.bigGroupThreshold))
        assertSizeOrderMatchesSort(big)

        let t = makeRandomTree(seed: 9, folders: 60, files: 300)
        let (s, _) = try runScan(t.root)
        assertSizeOrderMatchesSort(s.tree)
    }

    func assertSizeOrderMatchesSort(_ tree: FileTree, file: StaticString = #filePath, line: UInt = #line) {
        guard let so = tree.sizeOrder else { return XCTFail("not finalized", file: file, line: line) }
        XCTAssertEqual(so.order.count, tree.count, file: file, line: line)
        var bad = 0
        for d in 0 ..< tree.count where tree.isDirectory(NodeID(d)) && tree.childCount[d] > 0 {
            let want = tree.children(NodeID(d)).map { NodeID($0) }.sorted { a, b in
                tree.size[Int(a)] != tree.size[Int(b)] ? tree.size[Int(a)] > tree.size[Int(b)] : a < b
            }
            if Array(so.sortedChildren(of: NodeID(d), in: tree)) != want { bad += 1 }
        }
        XCTAssertEqual(bad, 0, "groups whose sizeOrder differs from a sort", file: file, line: line)
        XCTAssertEqual(so.order[0], 0, "slot 0 holds the root", file: file, line: line)
    }
}
