import XCTest
@testable import DirStatCore

/// Milestone 14 (P2-04): after any random sequence of detaches and reattaches, in any order that
/// reattaches an enclosing folder before the items inside it (siblings and unrelated items in
/// any order, not only last in, first out), a fresh roll-up over the non-tombstoned nodes equals the
/// incrementally maintained totals, item counts and extension statistics, hard link owners
/// follow the owner rule, and the size order matches a fresh one.
@MainActor
final class DetachReattachRandomTests: XCTestCase {
    private func assertEverythingMatchesAFreshComputation(_ tree: FileTree, _ context: String,
                                                           file: StaticString = #filePath, line: UInt = #line) {
        // Totals, logical sizes and item counts of every visible folder, from a fresh roll-up.
        assertLiveRollUpMatchesFresh(tree, file: file, line: line)
        XCTAssertEqual(tree.size[0], independentTotal(tree), "\(context): root total", file: file, line: line)
        // Extension statistics.
        let fresh = ExtensionStats(tree: tree)
        XCTAssertEqual(tree.extensionStats!.bytes, fresh.bytes, "\(context): extension bytes", file: file, line: line)
        XCTAssertEqual(tree.extensionStats!.files, fresh.files, "\(context): extension file counts", file: file, line: line)
        // Hard link owners are what the rule gives over the visible links.
        for g in tree.hardLinks.groups {
            let visible = g.links.filter { tree.isVisible($0) }
            guard !visible.isEmpty else { continue }
            let want = visible[HardLinkOwnerRule.owner(amongPaths: visible.map { tree.pathBytes(of: $0) })!]
            XCTAssertEqual(g.owner, want, "\(context): owner of the group containing \(tree.path(of: visible[0]))", file: file, line: line)
            for l in visible {
                XCTAssertEqual(tree.size[Int(l)], l == want ? g.allocated : 0, "\(context): size of a link", file: file, line: line)
            }
        }
        // Size order: the visible children of every folder, largest first. (Tombstoned children
        // sort after them in no defined order.)
        let freshOrder = SizeOrder(tree: tree)
        for d in 0 ..< tree.count where tree.isDirectory(NodeID(d)) && tree.isVisible(NodeID(d)) {
            let visible = tree.visibleChildCount(NodeID(d))
            XCTAssertEqual(Array(tree.sizeOrder!.sortedChildren(of: NodeID(d), in: tree).prefix(visible)),
                           Array(freshOrder.sortedChildren(of: NodeID(d), in: tree).prefix(visible)),
                           "\(context): size order of \(tree.path(of: NodeID(d)))", file: file, line: line)
        }
        // Tombstones and visibility agree.
        for i in 1 ..< tree.count where tree.isTombstoned(NodeID(i)) {
            XCTAssertFalse(tree.isVisible(NodeID(i)), file: file, line: line)
        }
    }

    /// Detached nodes that may be reattached now: no tombstoned ancestor above them.
    private func reattachable(_ detached: [NodeID], in tree: FileTree) -> [Int] {
        detached.indices.filter { k in
            var cur = tree.parent[Int(detached[k])]
            while cur != FileTree.noParent {
                if tree.isTombstoned(cur) { return false }
                cur = tree.parent[Int(cur)]
            }
            return true
        }
    }

    func testRandomInterleavedDetachesAndReattachesKeepEveryInvariant() throws {
        for seed in [11 as UInt64, 12, 13, 14] {
            let t = makeRandomTree(seed: seed, folders: 40, files: 160)
            let (s, _) = try runScan(t.root)
            let tree = s.tree
            let start = TreeSnapshot(tree)
            XCTAssertEqual(tree.size[0], independentTotal(tree))
            var rng = SeededRandom(seed: seed &* 31)
            var detached: [NodeID] = []

            for step in 0 ..< 120 {
                let context = "seed \(seed) step \(step)"
                let candidates = reattachable(detached, in: tree)
                if !candidates.isEmpty && rng.below(100) < 40 {
                    // Any detached node whose enclosing folders are back, not only the last one.
                    let id = detached.remove(at: candidates[rng.below(candidates.count)])
                    tree.reattach(id)
                    XCTAssertFalse(tree.isTombstoned(id), context)
                } else {
                    var id: NodeID
                    var tries = 0
                    repeat {
                        id = NodeID(1 + rng.below(tree.count - 1))
                        tries += 1
                    } while !tree.isVisible(id) && tries < 1_000
                    guard tree.isVisible(id) else { continue }
                    tree.detach(id)
                    detached.append(id)
                    XCTAssertTrue(tree.isTombstoned(id), context)
                }
                assertEverythingMatchesAFreshComputation(tree, context)
            }

            // Undo everything in a shuffled order: the start state comes back exactly.
            while !detached.isEmpty {
                let candidates = reattachable(detached, in: tree)
                XCTAssertFalse(candidates.isEmpty, "an outermost detached node always exists")
                tree.reattach(detached.remove(at: candidates[rng.below(candidates.count)]))
            }
            assertEverythingMatchesAFreshComputation(tree, "seed \(seed) all reattached")
            XCTAssertEqual(tree.tombstoneCount, 0)
            XCTAssertEqual(TreeSnapshot(tree), start, "seed \(seed): detaching and reattaching everything restores the exact start state")
        }
    }
}
