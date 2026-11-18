import AppKit
import DirStatCore
import XCTest
@testable import DirStatUI

/// A builder tree: root "scan" with
///   big/          (listed) 3 files: b1 300, b2 100, b3 200
///   small/        (listed) 1 file s1 10, and sub/ (listed) 1 file d1 5
///   pending/      (not listed yet)
///   top.txt       1000
@MainActor
private func makeTree(listPending: Bool = false) -> (FileTree, [String: NodeID]) {
    let t = FileTree(rootName: "/scan", extensions: ["", "txt", "bin"], reserveNodes: 64)
    var ids: [String: NodeID] = [:]
    t.beginChildren(of: 0)
    ids["big"] = t.appendChild(name: Array("big".utf8), isDirectory: true, size: 0, ext: 0, mtime: 100)
    ids["small"] = t.appendChild(name: Array("small".utf8), isDirectory: true, size: 0, ext: 0, mtime: 300)
    ids["pending"] = t.appendChild(name: Array("pending".utf8), isDirectory: true, size: 0, ext: 0, mtime: 200)
    ids["top.txt"] = t.appendChild(name: Array("top.txt".utf8), isDirectory: false, size: 1000, ext: 1, mtime: 50)
    t.endChildren()
    t.beginChildren(of: ids["big"]!)
    ids["b1"] = t.appendChild(name: Array("b1.bin".utf8), isDirectory: false, size: 300, ext: 2, mtime: 1)
    ids["b2"] = t.appendChild(name: Array("b2.bin".utf8), isDirectory: false, size: 100, ext: 2, mtime: 3)
    ids["b3"] = t.appendChild(name: Array("b3.bin".utf8), isDirectory: false, size: 200, ext: 2, mtime: 2)
    t.endChildren()
    t.beginChildren(of: ids["small"]!)
    ids["s1"] = t.appendChild(name: Array("s1.txt".utf8), isDirectory: false, size: 10, ext: 1, mtime: 1)
    ids["sub"] = t.appendChild(name: Array("sub".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1)
    t.endChildren()
    t.beginChildren(of: ids["sub"]!)
    ids["d1"] = t.appendChild(name: Array("d1.txt".utf8), isDirectory: false, size: 5, ext: 1, mtime: 1)
    t.endChildren()
    if listPending { listPendingFolder(t, ids["pending"]!, bytes: 5000) }
    t.rollUp()
    return (t, ids)
}

@MainActor
@discardableResult
private func listPendingFolder(_ t: FileTree, _ dir: NodeID, bytes: UInt64) -> NodeID {
    t.beginChildren(of: dir)
    let f = t.appendChild(name: Array("p1.bin".utf8), isDirectory: false, size: bytes, ext: 2, mtime: 1)
    t.endChildren()
    t.rollUp()
    return f
}

/// An outline view in an offscreen window, driven like the SwiftUI side drives it.
@MainActor
private final class Harness {
    let app: AppState
    var tree: FileTree
    var restore: RescanRestore?
    let controller: TreeOutlineController
    let window: NSWindow
    var state: ScanState
    var clock: TimeInterval = 1000
    var mouseDown = false
    private var tick: UInt64 = 0
    let suite = "TreePaneTests-\(UUID().uuidString)"

    init(tree: FileTree, state: ScanState = .loaded(.complete), restore: RescanRestore? = nil, height: CGFloat = 600) {
        app = AppState(defaults: UserDefaults(suiteName: suite)!, probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in 0 },
                       usesTimer: false)
        self.tree = tree
        self.restore = restore
        self.state = state
        controller = TreeOutlineController(app: app)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = controller.makeView()
        scroll.frame = window.contentView!.bounds
        scroll.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(scroll)
        controller.treeSource = { [unowned self] in self.tree }
        controller.restoreSource = { [unowned self] in self.restore }
        controller.now = { [unowned self] in self.clock }
        controller.isMouseDown = { [unowned self] in self.mouseDown }
        app.selection.reset(tree: tree)
        update()
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    var outline: TreeOutlineView { controller.outline! }
    var model: TreeOutlineModel { controller.model }

    /// One shell tick.
    func update() {
        tick += 1
        controller.update(TreeInputs(treeID: ObjectIdentifier(tree), tick: tick, state: state,
                                     selectionSerial: app.selection.lastChange.serial, zoomRoot: app.selection.zoomRoot,
                                     formatter: SizeFormatter(locale: Locale(identifier: "en_US")), access: .granted))
        outline.layoutSubtreeIfNeeded()
    }

    func item(_ id: NodeID) -> TreeItem { model.item(id) }

    /// What the outline view itself shows as children of `id`.
    func shownChildren(_ id: NodeID) -> [NodeID] {
        let it = item(id)
        return (0 ..< outline.numberOfChildren(ofItem: it)).map { (outline.child($0, ofItem: it) as! TreeItem).id }
    }

    func isExpanded(_ id: NodeID) -> Bool {
        model.existingItem(id).map { outline.isItemExpanded($0) } ?? false
    }
}

@MainActor
final class TreeOutlineModelTests: XCTestCase {
    func testWrappersExistOnlyUnderExpandedFolders() {
        let (t, ids) = makeTree()
        let h = Harness(tree: t)
        XCTAssertTrue(h.isExpanded(0), "the root is expanded as soon as it is listed")
        // Root plus its four children; nothing below them.
        XCTAssertEqual(h.model.wrapperCount, 5)
        XCTAssertNil(h.model.existingItem(ids["b1"]!))
        h.outline.expandItem(h.item(ids["big"]!))
        XCTAssertEqual(h.model.wrapperCount, 8)
        XCTAssertNotNil(h.model.existingItem(ids["b1"]!))
        XCTAssertNil(h.model.existingItem(ids["d1"]!))
        XCTAssertEqual(h.app.treeMemory.expanded, [0, ids["big"]!])
    }

    func testDefaultOrderIsSizeDescendingAndPendingFolderHasNoChildren() {
        let (t, ids) = makeTree()
        let h = Harness(tree: t, state: .scanning)
        XCTAssertEqual(h.shownChildren(0), [ids["top.txt"]!, ids["big"]!, ids["small"]!, ids["pending"]!])
        XCTAssertFalse(h.model.isExpandable(ids["pending"]!), "a pending folder has no disclosure contents (P1-03)")
        XCTAssertFalse(h.outline.isExpandable(h.item(ids["pending"]!)))
        XCTAssertEqual(h.model.childCount(of: h.item(ids["pending"]!)), 0)
        h.outline.expandItem(h.item(ids["big"]!))
        XCTAssertEqual(h.shownChildren(ids["big"]!), [ids["b1"]!, ids["b3"]!, ids["b2"]!])
    }

    func testIdentityAndExpansionSurviveListingAndFinalize() {
        let (t, ids) = makeTree()
        let h = Harness(tree: t, state: .scanning)
        let pendingItem = h.item(ids["pending"]!)
        h.outline.expandItem(h.item(ids["big"]!))
        h.outline.selectRowIndexes(IndexSet(integer: h.outline.row(forItem: h.item(ids["b2"]!))), byExtendingSelection: false)
        XCTAssertEqual(h.app.selection.selected, ids["b2"]!)

        // The pending folder gets listed: same wrapper, now expandable, nothing else reloads.
        listPendingFolder(t, ids["pending"]!, bytes: 5000)
        h.clock += 2
        h.update()
        XCTAssertTrue(h.item(ids["pending"]!) === pendingItem)
        XCTAssertTrue(h.outline.isExpandable(pendingItem), "the row gains its disclosure triangle once listed")
        XCTAssertTrue(h.isExpanded(ids["big"]!))
        // Live re-sort moved the now largest folder to the top, the selection stayed.
        XCTAssertEqual(h.shownChildren(0).first, ids["pending"]!)
        XCTAssertEqual(h.outline.selectedRow, h.outline.row(forItem: h.item(ids["b2"]!)))

        // Finalize and loaded: still the same items, expansion and selection.
        t.finalize()
        h.state = .loaded(.complete)
        h.update()
        XCTAssertTrue(h.item(ids["pending"]!) === pendingItem)
        XCTAssertTrue(h.isExpanded(ids["big"]!))
        XCTAssertEqual(h.app.selection.selected, ids["b2"]!)
        XCTAssertEqual(h.outline.selectedRow, h.outline.row(forItem: h.item(ids["b2"]!)))
    }

    func testSortOrderPerColumn() {
        let (t, ids) = makeTree(listPending: true)
        let h = Harness(tree: t)
        h.outline.expandItem(h.item(ids["big"]!))
        let big = ids["big"]!
        h.controller.applySort(ChildSort(.name, ascending: true))
        XCTAssertEqual(h.shownChildren(0), [ids["big"]!, ids["pending"]!, ids["small"]!, ids["top.txt"]!])
        XCTAssertEqual(h.shownChildren(big), [ids["b1"]!, ids["b2"]!, ids["b3"]!])
        XCTAssertTrue(h.isExpanded(big), "expansion survives a header click")
        h.controller.applySort(ChildSort(.modified, ascending: false))
        XCTAssertEqual(h.shownChildren(big), [ids["b2"]!, ids["b3"]!, ids["b1"]!])
        XCTAssertEqual(h.shownChildren(0), [ids["small"]!, ids["pending"]!, ids["big"]!, ids["top.txt"]!])
        h.controller.applySort(ChildSort(.itemCount, ascending: false))
        XCTAssertEqual(h.shownChildren(0), [ids["big"]!, ids["small"]!, ids["pending"]!, ids["top.txt"]!],
                       "big and small have 3 items each (tie by ID), pending 1, a file 0")
        h.controller.applySort(ChildSort(.size, ascending: true))
        XCTAssertEqual(h.shownChildren(big), [ids["b2"]!, ids["b3"]!, ids["b1"]!])
        XCTAssertEqual(h.app.treeMemory.sort, ChildSort(.size, ascending: true))
    }

    func testTombstonedNodesNeverAppear() async {
        let (t, ids) = makeTree(listPending: true)
        t.finalize()
        let h = Harness(tree: t)
        h.outline.expandItem(h.item(ids["big"]!))
        h.outline.expandItem(h.item(ids["small"]!))
        await t.mutationGate.mutate(t) { m in
            _ = m.detach(ids["b3"]!)
            _ = m.detach(ids["s1"]!)
            _ = m.detach(ids["sub"]!)
        }
        h.app.noteTreeMutated()
        h.update()
        XCTAssertEqual(h.shownChildren(ids["big"]!), [ids["b1"]!, ids["b2"]!])
        XCTAssertFalse(h.model.isExpandable(ids["small"]!), "a folder whose children are all trashed has none to show")
        XCTAssertTrue(h.shownChildren(0).contains(ids["small"]!), "the folder itself is still there")
        XCTAssertTrue(h.isExpanded(ids["big"]!))
        // Undo brings them back in order.
        await t.mutationGate.mutate(t) { m in _ = m.reattach(ids["b3"]!) }
        h.update()
        XCTAssertEqual(h.shownChildren(ids["big"]!), [ids["b1"]!, ids["b3"]!, ids["b2"]!])
    }

    func testVanishedFolderDisappearsMidScan() async {
        let (t, ids) = makeTree()
        let h = Harness(tree: t, state: .scanning)
        h.mouseDown = true   // membership changes apply even while re-sorting is paused
        await t.mutationGate.mutate(t) { m in _ = m.detach(ids["pending"]!) }
        h.update()
        XCTAssertFalse(h.shownChildren(0).contains(ids["pending"]!))
    }

    func testLiveResortPausesAndAnchorsSelection() {
        let (t, ids) = makeTree()
        let h = Harness(tree: t, state: .scanning)
        let before = h.shownChildren(0)
        h.outline.selectRowIndexes(IndexSet(integer: h.outline.row(forItem: h.item(ids["small"]!))), byExtendingSelection: false)

        listPendingFolder(t, ids["pending"]!, bytes: 50_000)
        h.mouseDown = true
        h.clock += 5
        h.update()
        XCTAssertEqual(h.shownChildren(0), before, "no re-sort while the mouse is down")

        h.mouseDown = false
        h.clock += 0.2
        h.update()
        XCTAssertEqual(h.shownChildren(0).first, ids["pending"]!, "re-sorted once the mouse is up")
        XCTAssertEqual(h.outline.selectedRow, h.outline.row(forItem: h.item(ids["small"]!)))
        XCTAssertEqual(h.app.selection.selected, ids["small"]!)
    }

    func testResortRespectsOneSecondTick() {
        let (t, ids) = makeTree()
        let h = Harness(tree: t, state: .scanning)
        h.clock += 2
        h.update()   // re-sort ran now
        listPendingFolder(t, ids["pending"]!, bytes: 50_000)
        h.clock += 0.3
        h.update()
        XCTAssertNotEqual(h.shownChildren(0).first, ids["pending"]!, "less than a second since the last re-sort")
        h.clock += 0.8
        h.update()
        XCTAssertEqual(h.shownChildren(0).first, ids["pending"]!)
    }

    func testResortPolicy() {
        XCTAssertTrue(ResortPolicy.isPaused(mouseDown: true, menuOpen: false, lastUserScroll: nil, now: 10))
        XCTAssertTrue(ResortPolicy.isPaused(mouseDown: false, menuOpen: true, lastUserScroll: nil, now: 10))
        XCTAssertTrue(ResortPolicy.isPaused(mouseDown: false, menuOpen: false, lastUserScroll: 9.5, now: 10))
        XCTAssertFalse(ResortPolicy.isPaused(mouseDown: false, menuOpen: false, lastUserScroll: 8.9, now: 10))
        XCTAssertFalse(ResortPolicy.isPaused(mouseDown: false, menuOpen: false, lastUserScroll: nil, now: 10))
        XCTAssertTrue(ResortPolicy.isDue(lastResort: nil, now: 0))
        XCTAssertFalse(ResortPolicy.isDue(lastResort: 9.5, now: 10))
        XCTAssertTrue(ResortPolicy.isDue(lastResort: 9, now: 10))
    }

    func testHugeFolderIsNotLiveResortedButIsAtFinalize() {
        let n = TreeOutlineModel.liveResortChildLimit + 1
        let t = FileTree(rootName: "/huge", extensions: ["", "bin"], reserveNodes: n + 8)
        t.beginChildren(of: 0)
        for k in 0 ..< n { t.appendChild(name: Array("f\(k)".utf8), isDirectory: false, size: UInt64(k % 97), ext: 1, mtime: 0) }
        t.endChildren()
        t.rollUp()
        let model = TreeOutlineModel()
        model.reset(tree: t, sort: .sizeDescending)
        let root = model.item(0)
        let first = model.children(of: root)
        XCTAssertEqual(first.count, n)
        t.rollUp()   // bumps the revision, as a live merge would
        XCTAssertEqual(model.orderChange(for: root, liveOnly: true), .unchanged, "above the limit: not live")
        t.finalize()
        XCTAssertEqual(model.orderChange(for: root, liveOnly: false), .unchanged, "same order, nothing to apply")
    }

    func testOrderChangeKinds() {
        let (t, ids) = makeTree()
        let model = TreeOutlineModel()
        model.reset(tree: t, sort: .sizeDescending)
        let root = model.item(0)
        _ = model.children(of: root)
        XCTAssertEqual(model.orderChange(for: root, liveOnly: true), .unchanged)
        listPendingFolder(t, ids["pending"]!, bytes: 9999)
        guard case .reordered(let order) = model.orderChange(for: root, liveOnly: true) else { return XCTFail() }
        XCTAssertEqual(order.first, ids["pending"]!)
        model.setSort(ChildSort(.name, ascending: true))
        XCTAssertNil(root.childOrder, "a new sort rebuilds orders on demand")
    }

    func testMovesTurnOldOrderIntoNew() {
        let old: [NodeID] = [1, 2, 3, 4, 5, 6]
        let new: [NodeID] = [4, 1, 2, 6, 3, 5]
        let moves = TreeOutlineController.moves(from: old, to: new, limit: 10)!
        var cur = old
        for m in moves { cur.insert(cur.remove(at: m.from), at: m.to) }
        XCTAssertEqual(cur, new)
        XCTAssertNil(TreeOutlineController.moves(from: old, to: Array(old.reversed()), limit: 2), "too many moves")
        XCTAssertEqual(TreeOutlineController.moves(from: old, to: old, limit: 0)?.count, 0)
    }

    func testManyMovesFallBackToReloadKeepingExpansion() {
        let t = FileTree(rootName: "/r", extensions: ["", "bin"], reserveNodes: 2000)
        t.beginChildren(of: 0)
        let a = t.appendChild(name: Array("a".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        t.endChildren()
        t.beginChildren(of: a)
        var dirs: [NodeID] = []
        for k in 0 ..< 600 { dirs.append(t.appendChild(name: Array("d\(k)".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)) }
        t.endChildren()
        for (k, d) in dirs.enumerated() {
            t.beginChildren(of: d)
            t.appendChild(name: Array("f".utf8), isDirectory: false, size: UInt64(k + 1), ext: 1, mtime: 0)
            t.endChildren()
        }
        t.rollUp()
        let h = Harness(tree: t, state: .scanning)
        h.outline.expandItem(h.item(a))
        h.outline.expandItem(h.item(dirs[10]))
        XCTAssertEqual(h.shownChildren(a).first, dirs.last!)
        // Ascending by size is the reverse: hundreds of moves, so the folder reloads.
        h.controller.applySort(ChildSort(.size, ascending: true))
        XCTAssertEqual(h.shownChildren(a).first, dirs.first!)
        XCTAssertTrue(h.isExpanded(dirs[10]))
        XCTAssertTrue(h.app.treeMemory.expanded.contains(dirs[10]))
    }

    func testExternalSelectionExpandsAncestorsWithoutEcho() {
        let (t, ids) = makeTree()
        let h = Harness(tree: t)
        let d1 = ids["d1"]!
        h.app.selection.select(d1, origin: .treemap)
        h.update()
        XCTAssertTrue(h.isExpanded(ids["small"]!))
        XCTAssertTrue(h.isExpanded(ids["sub"]!))
        XCTAssertEqual(h.outline.selectedRow, h.outline.row(forItem: h.item(d1)))
        XCTAssertEqual(h.app.selection.lastChange.origin, .treemap, "no echo back to the model")
        // A selection made in the tree is written with the tree's origin.
        h.outline.selectRowIndexes(IndexSet(integer: h.outline.row(forItem: h.item(ids["big"]!))), byExtendingSelection: false)
        XCTAssertEqual(h.app.selection.selected, ids["big"]!)
        XCTAssertEqual(h.app.selection.lastChange.origin, .tree)
        // Cleared elsewhere: the row is deselected.
        h.app.selection.select(nil, origin: .command)
        h.update()
        XCTAssertEqual(h.outline.selectedRow, -1)
    }

    func testRescanRestoreResolvesAsNodesAppear() {
        let (t, ids) = makeTree()
        let restore = RescanRestore(expandedPaths: ["/scan", "/scan/pending", "/scan/small", "/scan/small/sub", "/scan/gone"])
        let h = Harness(tree: t, state: .scanning, restore: restore)
        XCTAssertTrue(h.isExpanded(ids["small"]!))
        XCTAssertTrue(h.isExpanded(ids["sub"]!))
        XCTAssertFalse(h.isExpanded(ids["pending"]!), "still pending: waits")
        listPendingFolder(t, ids["pending"]!, bytes: 1)
        h.update()
        XCTAssertTrue(h.isExpanded(ids["pending"]!), "expanded as soon as it is listed (P2-13)")
        t.finalize()
        h.state = .loaded(.complete)
        h.update()
        XCTAssertTrue(h.isExpanded(ids["pending"]!))
    }

    func testPendingExpansionSet() {
        let (t, ids) = makeTree()
        var set = PendingExpansion(["/scan/small/sub", "/scan/small", "/scan/pending", "/scan/nope"])
        var expanded: Set<NodeID> = [0]
        let model = TreeOutlineModel()
        model.reset(tree: t, sort: .sizeDescending)
        let ready = set.resolve(in: t, isExpandable: model.isExpandable, isExpanded: { expanded.contains($0) })
        XCTAssertEqual(ready, [ids["small"]!, ids["sub"]!], "parents first; a child of a folder opened in the same pass")
        expanded.formUnion(ready)
        XCTAssertEqual(set.paths, ["/scan/nope", "/scan/pending"])
        set.dropAll()
        XCTAssertTrue(set.isEmpty, "unresolved entries are dropped at finalize")
    }

    func testRecursiveExpandIsCapped() {
        // A chain deeper than the cap.
        let t = FileTree(rootName: "/deep", extensions: [""], reserveNodes: 64)
        var cur: NodeID = 0
        var chain: [NodeID] = []
        for k in 0 ..< 12 {
            t.beginChildren(of: cur)
            cur = t.appendChild(name: Array("d\(k)".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
            t.endChildren()
            chain.append(cur)
        }
        t.beginChildren(of: cur)
        t.appendChild(name: Array("leaf".utf8), isDirectory: false, size: 1, ext: 0, mtime: 0)
        t.endChildren()
        t.rollUp()
        let h = Harness(tree: t)
        h.outline.expandItem(h.item(chain[0]), expandChildren: true)
        let open = chain.filter { h.isExpanded($0) }.count
        XCTAssertEqual(open, TreeOutlineView.recursiveDepthCap + 1)
        XCTAssertFalse(h.isExpanded(chain.last!))
    }

    func testZoomRootRowCarriesMagnifier() {
        let (t, ids) = makeTree(listPending: true)
        let ctx = TreeRowContext(zoomRoot: ids["small"]!)
        XCTAssertTrue(TreeRowFormat.content(for: ids["small"]!, in: t, context: ctx).glyphs.contains(.zoomRoot))
        XCTAssertFalse(TreeRowFormat.content(for: ids["big"]!, in: t, context: ctx).glyphs.contains(.zoomRoot))
    }
}

@MainActor
final class TreeRowFormatTests: XCTestCase {
    private let fmt = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US"))

    private func special() -> (FileTree, [String: NodeID]) {
        let t = FileTree(rootName: "/s", extensions: ["", "mov"], reserveNodes: 64)
        var ids: [String: NodeID] = [:]
        t.beginChildren(of: 0)
        ids["cloud"] = t.appendChild(name: Array("movie.mov".utf8), isDirectory: false, size: 0, ext: 1, mtime: 0,
                                     logical: 1_200_000_000, flags: .dataless)
        ids["cloudDir"] = t.appendChild(name: Array("Archive".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0,
                                        flags: [.dataless, .listed, .complete])
        ids["vol"] = t.appendChild(name: Array("Backup".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0,
                                   flags: [.mountPoint, .listed, .complete])
        ids["locked"] = t.appendChild(name: Array("Mail".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0,
                                      flags: [.inaccessible, .listed, .complete])
        ids["partial"] = t.appendChild(name: Array("Half".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0,
                                       flags: .containsIncomplete)
        ids["link"] = t.appendChild(name: Array("alias".utf8), isDirectory: false, size: 4096, ext: 0, mtime: 0, flags: .symlink)
        ids["file"] = t.appendChild(name: Array("a.mov".utf8), isDirectory: false, size: 2_000_000, ext: 1, mtime: 1_700_000_000,
                                    logical: 1_999_000)
        t.endChildren()
        t.beginChildren(of: ids["partial"]!)
        ids["unlisted"] = t.appendChild(name: Array("never".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0,
                                        flags: .incomplete)
        ids["half.bin"] = t.appendChild(name: Array("x".utf8), isDirectory: false, size: 500, ext: 0, mtime: 0)
        t.endChildren()
        t.rollUp()
        return (t, ids)
    }

    func testPlaceholdersAndBadges() {
        let (t, ids) = special()
        let ctx = TreeRowContext(formatter: fmt)
        let cloud = TreeRowFormat.content(for: ids["cloud"]!, in: t, context: ctx)
        XCTAssertEqual(cloud.sizeText, "Zero bytes")
        XCTAssertEqual(cloud.sizeBadge, .cloud)
        XCTAssertEqual(cloud.sizeTooltip, "1.20 GB in iCloud, zero bytes on this Mac")

        let cloudDir = TreeRowFormat.content(for: ids["cloudDir"]!, in: t, context: ctx)
        XCTAssertEqual(cloudDir.note, "In iCloud, not downloaded")
        XCTAssertEqual(cloudDir.sizeBadge, .cloud)

        let vol = TreeRowFormat.content(for: ids["vol"]!, in: t, context: ctx)
        XCTAssertEqual(vol.sizeText, "—", "never zero")
        XCTAssertEqual(vol.note, "Other volume, not scanned")
        XCTAssertEqual(vol.icon, .volume)
        XCTAssertNil(vol.fraction)

        let locked = TreeRowFormat.content(for: ids["locked"]!, in: t, context: ctx)
        XCTAssertEqual(locked.sizeText, "—")
        XCTAssertTrue(locked.glyphs.contains(.lock))
        XCTAssertEqual(locked.itemsText, "")

        let unlisted = TreeRowFormat.content(for: ids["unlisted"]!, in: t, context: ctx)
        XCTAssertEqual(unlisted.sizeBadge, .lowerBound)
        XCTAssertEqual(unlisted.note, "Not scanned")
        XCTAssertTrue(unlisted.sizeTooltip!.hasPrefix("Not fully scanned, lower bound"))

        let link = TreeRowFormat.content(for: ids["link"]!, in: t, context: ctx)
        XCTAssertEqual(link.icon, .symlink)

        let file = TreeRowFormat.content(for: ids["file"]!, in: t, context: ctx)
        XCTAssertEqual(file.sizeText, "2.00 MB")
        XCTAssertTrue(file.sizeTooltip!.contains("2.00 MB on disk"))
        XCTAssertTrue(file.sizeTooltip!.contains("2.00 MB logical size (1,999,000 bytes)"))
        XCTAssertEqual(file.icon, .file(1))
        XCTAssertFalse(file.modifiedText.isEmpty)
        XCTAssertEqual(file.itemsText, "")
    }

    /// VoiceOver reads the row's states, not just the visible text (M15 accessibility).
    func testVoiceOverTextCarriesIncompleteCloudAndOtherVolumeStates() {
        let (t, ids) = special()
        let ctx = TreeRowContext(formatter: fmt, fullDiskAccess: .notGranted)
        func c(_ k: String) -> TreeRowContent { TreeRowFormat.content(for: ids[k]!, in: t, context: ctx) }
        XCTAssertEqual(c("vol").accessibilityName, "Backup, other volume, not scanned")
        XCTAssertEqual(c("vol").accessibilitySize, "No size")
        XCTAssertEqual(c("cloud").accessibilitySize, "Zero bytes, in iCloud, not downloaded")
        XCTAssertEqual(c("cloudDir").accessibilityName, "Archive, folder, in iCloud, not downloaded")
        XCTAssertEqual(c("partial").accessibilitySize, "500 bytes, lower bound, not fully scanned")
        XCTAssertEqual(c("unlisted").accessibilityName, "never, folder, not scanned")
        XCTAssertEqual(c("locked").accessibilityName, "Mail, folder, could not be read")
        XCTAssertEqual(c("link").accessibilityName, "alias, symbolic link, not followed")
        XCTAssertEqual(c("file").accessibilityName, "a.mov", "a plain file is just its name")
        XCTAssertEqual(c("file").accessibilitySize, "2.00 MB")
    }

    func testLogicalSizeTooltipSettingKeepsTheNotes() {
        let (t, ids) = special()
        let off = TreeRowContext(formatter: fmt, showsLogicalSize: false)
        XCTAssertNil(TreeRowFormat.content(for: ids["file"]!, in: t, context: off).sizeTooltip,
                     "a plain file has nothing left to say")
        XCTAssertEqual(TreeRowFormat.content(for: ids["partial"]!, in: t, context: off).sizeTooltip,
                       TreeRowFormat.lowerBoundTooltip, "the lower-bound note stays, the sizes go")
        XCTAssertEqual(TreeRowFormat.content(for: ids["cloud"]!, in: t, context: off).sizeTooltip,
                       "1.20 GB in iCloud, zero bytes on this Mac", "the cloud note is not the logical-size tooltip")
        let on = TreeRowFormat.content(for: ids["partial"]!, in: t, context: TreeRowContext(formatter: fmt))
        XCTAssertEqual(on.sizeTooltip?.components(separatedBy: "\n").count, 3)
    }

    func testLowerBoundBadgeOnAncestors() {
        let (t, ids) = special()
        let c = TreeRowFormat.content(for: ids["partial"]!, in: t, context: TreeRowContext(formatter: fmt))
        XCTAssertEqual(c.sizeBadge, .lowerBound, "a folder containing an unlisted folder is a lower bound too")
        XCTAssertEqual(c.sizeText, "500 bytes")
        XCTAssertTrue(c.sizeTooltip!.hasPrefix(TreeRowFormat.lowerBoundTooltip))
        XCTAssertNil(c.note)
    }

    func testSpinnerOnlyWhileScanningAndUnfinished() {
        let (t, ids) = makeTree()
        let scanning = TreeRowContext(formatter: fmt, isScanning: true)
        let pending = TreeRowFormat.content(for: ids["pending"]!, in: t, context: scanning)
        XCTAssertTrue(pending.showsSpinner)
        XCTAssertEqual(pending.sizeText, "", "no size before the listing")
        XCTAssertNil(pending.fraction)
        XCTAssertFalse(TreeRowFormat.content(for: ids["big"]!, in: t, context: scanning).showsSpinner)
        XCTAssertFalse(TreeRowFormat.content(for: ids["pending"]!, in: t, context: TreeRowContext(formatter: fmt)).showsSpinner)
    }

    func testPercentOfParent() {
        XCTAssertEqual(TreeRowFormat.percentOfParent(child: 5, parent: 0), 0, "a zero-size parent is 0, never NaN")
        XCTAssertEqual(TreeRowFormat.percentOfParent(child: 1, parent: 4), 0.25)
        XCTAssertEqual(TreeRowFormat.percentOfParent(child: 9, parent: 4), 1, "clamped")
        XCTAssertEqual(TreeRowFormat.percentString(0), "0%")
        XCTAssertEqual(TreeRowFormat.percentString(0.00001), "<0.1%")
        XCTAssertEqual(TreeRowFormat.percentString(0.421), "42.1%")
        XCTAssertEqual(TreeRowFormat.percentString(0.99999), "100%")
        XCTAssertEqual(TreeRowFormat.percentString(1), "100%")
        let (t, ids) = makeTree(listPending: true)
        let c = TreeRowFormat.content(for: ids["b1"]!, in: t, context: TreeRowContext(formatter: fmt))
        XCTAssertEqual(c.fraction!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(c.percentText, "50.0%")
        XCTAssertNil(TreeRowFormat.content(for: 0, in: t, context: TreeRowContext(formatter: fmt)).fraction, "root: no parent")
    }

    func testInaccessibleWordingFollowsAccess() {
        XCTAssertEqual(TreeRowFormat.inaccessibleNote(.privacy, access: .notGranted), "Needs Full Disk Access")
        XCTAssertEqual(TreeRowFormat.inaccessibleNote(.privacy, access: .granted), "Protected by macOS")
        XCTAssertEqual(TreeRowFormat.inaccessibleNote(.privacy, access: .unknown), "May need Full Disk Access")
        XCTAssertEqual(TreeRowFormat.inaccessibleNote(.permissions, access: .granted), "No permission")
        XCTAssertEqual(TreeRowFormat.inaccessibleNote(.other(EIO), access: .granted), "Could not be read")
    }
}

/// The locked budget: expanding a folder with 100k children in 200 ms or less (and sorting it).
@MainActor
final class TreePerformanceTests: XCTestCase {
    func testExpandAndSortHundredThousandChildren() {
        let n = 100_000
        let t = FileTree(rootName: "/perf", extensions: ["", "bin"], reserveNodes: n + 8)
        t.beginChildren(of: 0)
        let big = t.appendChild(name: Array("big".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        t.endChildren()
        t.beginChildren(of: big)
        var rng = SeededRandom(seed: 7)
        for k in 0 ..< n {
            t.appendChild(name: Array("file-\(k).bin".utf8), isDirectory: false, size: UInt64(rng.below(1 << 30)), ext: 1,
                          mtime: UInt32(rng.below(1 << 30)))
        }
        t.endChildren()
        t.rollUp()
        t.finalize()
        let h = Harness(tree: t)
        let item = h.item(big)

        let t0 = DispatchTime.now().uptimeNanoseconds
        h.outline.expandItem(item)
        h.outline.layoutSubtreeIfNeeded()
        h.window.displayIfNeeded()
        let expandMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        XCTAssertEqual(h.outline.numberOfChildren(ofItem: item), n)

        let t1 = DispatchTime.now().uptimeNanoseconds
        h.controller.applySort(ChildSort(.name, ascending: true))
        h.window.displayIfNeeded()
        let sortMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6
        XCTAssertTrue(h.isExpanded(big))

        print("TreePerformance: expand 100k children \(String(format: "%.1f", expandMs)) ms, re-sort by name \(String(format: "%.1f", sortMs)) ms")
        #if DEBUG
        let budget = 1500.0   // unoptimized build; the 200 ms budget is checked in release
        #else
        let budget = 200.0
        #endif
        XCTAssertLessThan(expandMs, budget)
        XCTAssertLessThan(sortMs, budget)
    }
}

// Milestone 9 additions.

@MainActor
extension TreeRowFormatTests {
    private func plainTree() -> (FileTree, [String: NodeID]) {
        let t = FileTree(rootName: "/p", extensions: ["", "txt"], reserveNodes: 32)
        var ids: [String: NodeID] = [:]
        t.beginChildren(of: 0)
        ids["dir"] = t.appendChild(name: Array("dir".utf8), isDirectory: true, size: 0, ext: 0, mtime: 1_000_000_000)
        ids["empty"] = t.appendChild(name: Array("empty".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        ids["pending"] = t.appendChild(name: Array("pending".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        ids["file"] = t.appendChild(name: Array("f.txt".utf8), isDirectory: false, size: 10, ext: 1, mtime: 0)
        t.endChildren()
        t.beginChildren(of: ids["dir"]!)
        for i in 0 ..< 3 { _ = t.appendChild(name: Array("c\(i).txt".utf8), isDirectory: false, size: 100, ext: 1, mtime: 5) }
        t.endChildren()
        t.beginChildren(of: ids["empty"]!)
        t.endChildren()
        t.rollUp()
        return (t, ids)
    }

    func testItemCountsAndDates() {
        let f = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US"))
        let (t, ids) = plainTree()
        let ctx = TreeRowContext(formatter: f, isScanning: true)
        XCTAssertEqual(TreeRowFormat.content(for: ids["dir"]!, in: t, context: ctx).itemsText, "3", "folders show their item count")
        XCTAssertEqual(TreeRowFormat.content(for: ids["empty"]!, in: t, context: ctx).itemsText, "0")
        XCTAssertEqual(TreeRowFormat.content(for: ids["pending"]!, in: t, context: ctx).itemsText, "", "not listed: no count yet")
        XCTAssertEqual(TreeRowFormat.content(for: ids["file"]!, in: t, context: ctx).itemsText, "", "files have no item count")
        // A missing modification time is blank, never 1970.
        XCTAssertEqual(TreeRowFormat.content(for: ids["file"]!, in: t, context: ctx).modifiedText, "")
        // 2001-09-09 UTC: medium date style always carries the year (relative words only apply near today).
        let old = TreeRowFormat.content(for: ids["dir"]!, in: t, context: ctx).modifiedText
        XCTAssertTrue(old.contains("2001"), old)
        // A recent date still formats (relative words like "Today" depend on the locale).
        let recent = TreeRowFormat.dateString(UInt32(Date().timeIntervalSince1970))
        XCTAssertFalse(recent.isEmpty)
    }

    func testPercentOfParentForEmptyAndTinyFolders() {
        let (t, ids) = plainTree()
        let c = TreeRowFormat.content(for: ids["empty"]!, in: t, context: TreeRowContext())
        XCTAssertEqual(c.percentText, "0%", "an empty folder under a non-empty parent is 0%")
        // Everything under a zero-size parent is 0%, not NaN.
        let z = FileTree(rootName: "/z", extensions: [""], reserveNodes: 8)
        z.beginChildren(of: 0)
        let only = z.appendChild(name: Array("e".utf8), isDirectory: false, size: 0, ext: 0, mtime: 0)
        z.endChildren()
        z.rollUp()
        XCTAssertEqual(TreeRowFormat.content(for: only, in: z, context: TreeRowContext()).percentText, "0%")
    }
}
