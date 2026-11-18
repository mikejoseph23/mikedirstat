import XCTest
@testable import DirStatCore

/// Milestone 5: extension rule, owner rule, store accessors, detach and reattach, mutation gate.
final class ExtensionRuleTests: XCTestCase {
    func testExtensionRule() {
        let cases: [(String, String?)] = [
            ("photo.JPG", "jpg"), ("archive.tar.gz", "gz"), ("name.tAr", "tar"),
            (".bashrc", nil), (".config.json", "json"), (".tar.gz", "gz"),
            ("noext", nil), ("file.", nil), ("a", nil), (".", nil), ("..", nil),
            ("v1.2", nil), ("build.123", nil), ("x.123a", "123a"), ("x.7z", "7z"),
            ("x.abcdefghijklmnop", "abcdefghijklmnop"),   // 16 characters
            ("x.abcdefghijklmnopq", nil),                 // 17 characters
            ("x.ab c", nil), ("x.ab\tc", nil), ("report.final draft", nil),
            ("x.ÄBC", "äbc"), ("x.日本", "日本"), ("x.éééééééééééééééé", "éééééééééééééééé"),
            ("x.éééééééééééééééééé", nil), ("x.1٢", nil),
        ]
        for (name, want) in cases {
            XCTAssertEqual(ExtensionRule.extensionOf(name), want, name)
        }
    }

    func testExtensionTableIsStableAndShared() {
        let t = ExtensionTable()
        let a = t.intern("jpg"), b = t.intern("png")
        XCTAssertEqual(t.intern("jpg"), a)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(t.name(a), "jpg")
        XCTAssertEqual(t.names[0], "")
    }
}

final class HardLinkOwnerRuleTests: XCTestCase {
    func testOwnerIsSmallestPathByUTF8BytesOverAnySubset() {
        let links = ["/z/b", "/a/c", "/a/b", "/m", "/a/b/../x"]
        XCTAssertEqual(links[HardLinkOwnerRule.owner(amongPaths: links)!], "/a/b")
        XCTAssertEqual(links.reversed()[HardLinkOwnerRule.owner(amongPaths: links.reversed())!], "/a/b")
        let rest = links.filter { $0 != "/a/b" && $0 != "/a/b/../x" }
        XCTAssertEqual(rest[HardLinkOwnerRule.owner(amongPaths: rest)!], "/a/c")
        XCTAssertNil(HardLinkOwnerRule.owner(amongPaths: [String]()))
        // Plain byte order, not locale order: uppercase sorts before lowercase, "é" after "z".
        let mixed = ["/b", "/B", "/é", "/z"]
        XCTAssertEqual(mixed[HardLinkOwnerRule.owner(amongPaths: mixed)!], "/B")
    }
}

final class FileTreeTests: XCTestCase {
    /// root/{a/{x.txt 100, y.bin 300, b/{z.txt 50}}, c.TXT 200, empty/}
    static func makeTree() -> FileTree {
        let t = FileTree(rootName: "/r", extensions: ["", "txt", "bin"], reserveNodes: 64)
        t.beginChildren(of: 0)
        let a = t.appendChild(name: Array("a".utf8), isDirectory: true, size: 0, ext: 0, mtime: 5)
        t.appendChild(name: Array("c.TXT".utf8), isDirectory: false, size: 200, ext: 1, mtime: 9)
        let empty = t.appendChild(name: Array("empty".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1)
        t.endChildren()
        t.beginChildren(of: a)
        t.appendChild(name: Array("x.txt".utf8), isDirectory: false, size: 100, ext: 1, mtime: 3)
        t.appendChild(name: Array("y.bin".utf8), isDirectory: false, size: 300, ext: 2, mtime: 2)
        let b = t.appendChild(name: Array("b".utf8), isDirectory: true, size: 0, ext: 0, mtime: 4)
        t.endChildren()
        t.beginChildren(of: empty)
        t.endChildren()
        t.beginChildren(of: b)
        t.appendChild(name: Array("z.txt".utf8), isDirectory: false, size: 50, ext: 1, mtime: 7)
        t.endChildren()
        t.rollUp()
        return t
    }

    func testRollUpPathsAndLookup() {
        let t = FileTreeTests.makeTree()
        XCTAssertEqual(t.size[0], 650)
        XCTAssertEqual(t.itemCount[0], 7)
        XCTAssertEqual(t.directoryState(0), .complete)
        let z = t.node(atPath: "/r/a/b/z.txt")!
        XCTAssertEqual(t.path(of: z), "/r/a/b/z.txt")
        XCTAssertEqual(t.node(atPath: "/r"), 0)
        XCTAssertEqual(t.node(atPath: "/r/a/"), t.node(atPath: "/r/a"))
        XCTAssertNil(t.node(atPath: "/r/a/nope"))
        XCTAssertNil(t.node(atPath: "/elsewhere/a"))
    }

    func testSortedChildViews() {
        let t = FileTreeTests.makeTree()
        let names = { (ids: [NodeID]) in ids.map { t.name($0) } }
        XCTAssertEqual(names(t.sortedChildren(of: 0, by: .sizeDescending)), ["a", "c.TXT", "empty"])
        XCTAssertEqual(names(t.sortedChildren(of: 0, by: ChildSort(.size, ascending: true))), ["empty", "c.TXT", "a"])
        XCTAssertEqual(names(t.sortedChildren(of: 0, by: ChildSort(.name, ascending: true))), ["a", "c.TXT", "empty"])
        XCTAssertEqual(names(t.sortedChildren(of: 0, by: ChildSort(.modified, ascending: false))), ["c.TXT", "a", "empty"])
        XCTAssertEqual(names(t.sortedChildren(of: 0, by: ChildSort(.itemCount, ascending: false))), ["a", "c.TXT", "empty"])
        XCTAssertFalse(t.isSortedViewStale(of: 0, by: .sizeDescending))
        t.rollUp()  // any change bumps the revision
        XCTAssertTrue(t.isSortedViewStale(of: 0, by: .sizeDescending))
        XCTAssertFalse(t.isSortedViewStale(of: 0, by: ChildSort(.name, ascending: true)))
        t.refreshSortedChildren(of: 0, by: .sizeDescending)
        XCTAssertFalse(t.isSortedViewStale(of: 0, by: .sizeDescending))
    }

    func testNaturalNameOrder() {
        func cmp(_ a: String, _ b: String) -> Int {
            Array(a.utf8).withUnsafeBufferPointer { x in Array(b.utf8).withUnsafeBufferPointer { y in FileTree.compareNames(x, y) } }
        }
        XCTAssertEqual(cmp("file2", "file10"), -1)
        XCTAssertEqual(cmp("File", "file"), -1)  // tie broken by raw bytes
        XCTAssertEqual(cmp("abc", "ABD"), -1)
        XCTAssertEqual(cmp("a01", "a1"), -1)   // equal value, raw bytes decide
        XCTAssertEqual(cmp("x", "x"), 0)
    }

    func testFinalizeBuildsExtensionStatsAndPalette() {
        let t = FileTreeTests.makeTree()
        t.finalize()
        let s = t.extensionStats!
        XCTAssertEqual(s.bytes[1], 350)  // txt: 200 + 100 + 50
        XCTAssertEqual(s.files[1], 3)
        XCTAssertEqual(s.bytes[2], 300)
        XCTAssertEqual(s.ranked, [1, 2])
        XCTAssertEqual(s.paletteSlot[1], 0)
        XCTAssertEqual(s.paletteSlot[2], 1)
    }

    func testDetachReattachRoundTripAndTombstonesAreSkipped() {
        let t = FileTreeTests.makeTree()
        t.finalize()
        let before = TreeSnapshot(t)
        let a = t.node(atPath: "/r/a")!
        let b = t.node(atPath: "/r/a/b")!
        let y = t.node(atPath: "/r/a/y.bin")!

        let e1 = t.detach(y)
        XCTAssertEqual(e1.rootDelta, -300)
        XCTAssertEqual(t.size[0], 350)
        XCTAssertEqual(t.size[Int(a)], 150)
        XCTAssertEqual(t.itemCount[0], 6)
        XCTAssertEqual(t.extensionStats!.bytes[2], 0)
        XCTAssertEqual(t.extensionStats!.files[2], 0)
        XCTAssertEqual(t.extensionStats!.ranked, [1])
        XCTAssertEqual(t.extensionStats!.paletteSlot[2], 1, "palette is frozen")
        XCTAssertNil(t.node(atPath: "/r/a/y.bin"))
        XCTAssertEqual(t.visibleChildCount(a), 2)
        XCTAssertFalse(t.sortedChildren(of: a).contains(y))
        XCTAssertEqual(t.sizeOrder!.sortedChildren(of: a, in: t).last, y, "tombstones sort last")
        assertLiveRollUpMatchesFresh(t)

        // Nested: detach the folder holding b, then undo in LIFO order.
        let e2 = t.detach(a)
        XCTAssertEqual(e2.rootDelta, -150)
        XCTAssertEqual(t.size[0], 200)
        XCTAssertEqual(t.itemCount[0], 2)
        XCTAssertNil(t.node(atPath: "/r/a/b/z.txt"))
        XCTAssertFalse(t.isVisible(b))
        XCTAssertEqual(t.extensionStats!.bytes[1], 200)
        assertLiveRollUpMatchesFresh(t)

        t.reattach(a)
        XCTAssertEqual(t.size[0], 350)
        t.reattach(y)
        XCTAssertEqual(TreeSnapshot(t), before)
        assertLiveRollUpMatchesFresh(t)
        // sizeOrder equals a fresh build after the round trip.
        XCTAssertEqual(t.sizeOrder!.order, SizeOrder(tree: t).order)
    }

    func testSizeOrderRepositionMatchesFreshSort() {
        let (tree, _) = SyntheticTree.make(nodes: 20_000, seed: 11)
        tree.finalize()
        var rng = SeededRandom(seed: 5)
        var detached: [NodeID] = []
        for _ in 0 ..< 40 {
            var id: NodeID
            repeat { id = NodeID(1 + rng.below(tree.count - 1)) } while !tree.isVisible(id)
            tree.detach(id)
            detached.append(id)
            XCTAssertEqual(tree.sizeOrder!.order, SizeOrder(tree: tree).order)
        }
        assertLiveRollUpMatchesFresh(tree)
        let fresh = ExtensionStats(tree: tree)
        XCTAssertEqual(tree.extensionStats!.bytes, fresh.bytes)
        XCTAssertEqual(tree.extensionStats!.files, fresh.files)
        for id in detached.reversed() { tree.reattach(id) }
        XCTAssertEqual(tree.sizeOrder!.order, SizeOrder(tree: tree).order)
        assertLiveRollUpMatchesFresh(tree)
    }
}

final class MutationGateTests: XCTestCase {
    @MainActor
    func testMutationCancelsReadersWaitsAndBumpsGeneration() async {
        let t = FileTreeTests.makeTree()
        t.finalize()
        let gate = t.mutationGate
        let g0 = gate.generation
        let reader = gate.beginRead()!
        XCTAssertFalse(reader.isCancelled)

        let ran = Box(false)
        let task = Task { @MainActor in
            await gate.mutate(t) { m in
                m.detach(t.node(atPath: "/r/c.TXT")!)
                ran.value = true
            }
        }
        // Let the mutation start: it cancels the reader and waits.
        for _ in 0 ..< 200 where !reader.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(reader.isCancelled)
        XCTAssertFalse(ran.value, "mutation must wait for the reader")
        XCTAssertNil(gate.beginRead(), "no new readers while a mutation is pending")

        gate.endRead(reader)
        await task.value
        XCTAssertTrue(ran.value)
        XCTAssertEqual(gate.generation, g0 + 1)
        XCTAssertFalse(gate.isCurrent(reader.generation), "the old reader's result must be discarded")
        XCTAssertEqual(t.size[0], 450)

        let next = gate.beginRead()!
        XCTAssertTrue(gate.isCurrent(next.generation))
        gate.endRead(next)
        XCTAssertEqual(gate.activeReaders, 0)
    }

    @MainActor
    func testLayoutStopsWhenItsTokenIsCancelled() async {
        let (tree, _) = SyntheticTree.make(nodes: 50_000, seed: 2)
        tree.finalize()
        let token = tree.mutationGate.beginRead()!
        token.cancelled.store(true, ordering: .releasing)
        let layout = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: 800, height: 600, token: token)
        XCTAssertTrue(layout.wasCancelled)
        tree.mutationGate.endRead(token)
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ v: T) { value = v }
}
