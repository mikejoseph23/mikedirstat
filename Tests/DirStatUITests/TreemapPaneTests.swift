import DirStatCore
import XCTest
@testable import DirStatUI

/// Milestone 10: zoom rules, the zoom commands on `AppState`, breadcrumb, empty states, hover
/// text and the render scheduler (newer request wins, generation gate, retry after a mutation).
@MainActor
final class TreemapPaneTests: XCTestCase {
    // makeSelectionTree():
    // root(0) ─ A(1) ─ A1(4) ─ deep.png(6)
    //         │      └ a.txt(5)
    //         ├ B(2) ─ b.jpg(7)
    //         └ x.txt(3)

    // MARK: Zoom rules (P1-13, P1-19, P2-11)

    func testDoubleClickDrillsExactlyOneLevel() {
        let t = makeSelectionTree()
        typealias R = TreemapZoomRules
        XCTAssertEqual(R.drillTarget(zoomRoot: 0, clicked: 6, in: t), 1, "deep file: the child of the root that holds it")
        XCTAssertEqual(R.drillTarget(zoomRoot: 1, clicked: 6, in: t), 4)
        XCTAssertEqual(R.drillTarget(zoomRoot: 0, clicked: 7, in: t), 2)
        XCTAssertNil(R.drillTarget(zoomRoot: 0, clicked: 3, in: t), "a file directly in the zoom root: nothing")
        XCTAssertNil(R.drillTarget(zoomRoot: 1, clicked: 5, in: t))
        XCTAssertNil(R.drillTarget(zoomRoot: 0, clicked: 0, in: t), "the zoom root's own remainder: nothing")
        XCTAssertNil(R.drillTarget(zoomRoot: 4, clicked: 7, in: t), "outside the zoom root")
    }

    func testDoubleClickLeavesTheSelectionValidInsideTheNewZoomRoot() {
        let t = makeSelectionTree()
        let m = SelectionModel()
        m.reset(tree: t)
        // First click selects, second drills in.
        m.select(6, origin: .treemap)
        let target = TreemapZoomRules.drillTarget(zoomRoot: m.zoomRoot, clicked: 6, in: t)!
        m.zoom(to: target, origin: .treemap)
        XCTAssertEqual(m.zoomRoot, 1)
        XCTAssertEqual(m.selected, 6)
        XCTAssertTrue(SelectionModel.isInSubtree(6, of: m.zoomRoot, in: t))
    }

    func testZoomIsRefusedOnFilesAndZeroByteFoldersButAllowedOnPackages() {
        let t = FileTree(rootName: "r", extensions: ["(no extension)", "dat"], reserveNodes: 32)
        t.beginChildren(of: 0)
        let empty = t.appendChild(name: Array("empty".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        let pkg = t.appendChild(name: Array("Thing.app".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0, flags: .package)
        let file = t.appendChild(name: Array("f.dat".utf8), isDirectory: false, size: 10, ext: 1, mtime: 0)
        t.endChildren()
        t.beginChildren(of: empty)
        t.endChildren()
        t.beginChildren(of: pkg)
        t.appendChild(name: Array("bin".utf8), isDirectory: false, size: 99, ext: 0, mtime: 0)
        t.endChildren()
        t.rollUp()
        XCTAssertFalse(TreemapZoomRules.isZoomable(file, in: t))
        XCTAssertFalse(TreemapZoomRules.isZoomable(empty, in: t))
        XCTAssertTrue(TreemapZoomRules.isZoomable(pkg, in: t))
        XCTAssertNil(TreemapZoomRules.drillTarget(zoomRoot: 0, clicked: empty, in: t))
    }

    func testZoomInTargetIsTheSelectedFolderOrTheFilesParent() {
        let t = makeSelectionTree()
        typealias R = TreemapZoomRules
        XCTAssertEqual(R.zoomInTarget(selection: 4, zoomRoot: 0, in: t), 4)
        XCTAssertEqual(R.zoomInTarget(selection: 6, zoomRoot: 0, in: t), 4)
        XCTAssertNil(R.zoomInTarget(selection: 6, zoomRoot: 4, in: t), "already zoomed there")
        XCTAssertNil(R.zoomInTarget(selection: 3, zoomRoot: 0, in: t), "a file in the scan root: its parent is the zoom root")
        XCTAssertNil(R.zoomInTarget(selection: nil, zoomRoot: 0, in: t))
    }

    func testBreadcrumbRunsFromTheScanRootToTheZoomRoot() {
        let t = makeSelectionTree()
        XCTAssertEqual(TreemapZoomRules.breadcrumb(zoomRoot: 0, in: t), [0])
        XCTAssertEqual(TreemapZoomRules.breadcrumb(zoomRoot: 4, in: t), [0, 1, 4])
    }

    // MARK: Zoom commands on AppState

    func testZoomCommandsAreUnavailableUntilLoaded() {
        let suite = "mds-treemap-tests-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let app = AppState(defaults: UserDefaults(suiteName: suite)!,
                           probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in 0 }, usesTimer: false)
        XCTAssertFalse(app.canZoomTreemap(to: 1))
        XCTAssertFalse(app.zoomTreemap(to: 1, origin: .command))
        XCTAssertFalse(app.zoomTreemapOut(origin: .command))
        XCTAssertFalse(app.resetTreemapZoom(origin: .command))
        XCTAssertFalse(app.zoomTreemapIn(origin: .command))
    }

    func testZoomCommandsOnALoadedScan() throws {
        let scan = try LoadedScan()
        defer { scan.cleanUp() }
        let app = scan.app
        let tree = try XCTUnwrap(app.tree)
        let a = try XCTUnwrap(tree.node(atPath: scan.root + "/A"))
        let a1 = try XCTUnwrap(tree.node(atPath: scan.root + "/A/A1"))
        let deep = try XCTUnwrap(tree.node(atPath: scan.root + "/A/A1/deep.png"))
        let empty = try XCTUnwrap(tree.node(atPath: scan.root + "/E"))

        XCTAssertFalse(app.zoomTreemap(to: deep, origin: .command), "never on files")
        XCTAssertFalse(app.zoomTreemap(to: empty, origin: .command), "never on zero-byte folders")
        XCTAssertFalse(app.canZoomTreemapOut)
        XCTAssertTrue(app.zoomTreemap(to: a1, origin: .command))
        XCTAssertEqual(app.selection.zoomRoot, a1)
        XCTAssertEqual(app.selection.lastChange.kind, .zoom)
        XCTAssertTrue(app.zoomTreemapOut(origin: .command))
        XCTAssertEqual(app.selection.zoomRoot, a)
        XCTAssertTrue(app.resetTreemapZoom(origin: .command))
        XCTAssertEqual(app.selection.zoomRoot, 0)

        app.selection.select(deep, origin: .tree)
        XCTAssertEqual(app.treemapZoomInTarget, a1)
        XCTAssertTrue(app.zoomTreemapIn(origin: .command))
        XCTAssertEqual(app.selection.zoomRoot, a1)
        XCTAssertEqual(app.selection.selected, deep, "zoom never changes the selection")

        // Breadcrumb: only ancestors of the zoom root.
        XCTAssertFalse(app.zoomTreemapOut(toAncestor: try XCTUnwrap(tree.node(atPath: scan.root + "/B")), origin: .treemap))
        XCTAssertTrue(app.zoomTreemapOut(toAncestor: 0, origin: .treemap))
        XCTAssertEqual(app.selection.zoomRoot, 0)

        // Highlight never changes the zoom.
        app.zoomTreemap(to: a1, origin: .command)
        app.selection.setHighlight(tree.ext[Int(deep)], origin: .extensionList)
        XCTAssertEqual(app.selection.zoomRoot, a1)
    }

    // MARK: Empty states (P1-17)

    /// A zoom restored by a rescan that was stopped early can land in a folder nothing was
    /// scanned in: say so instead of calling it empty (found in the Milestone 12 hands-on pass).
    func testZoomRootWithNothingScannedInAPartialResultIsSaidToBeUnscanned() {
        let t = makeSelectionTree()
        t.finalize()
        // A1 holds deep.png; pretend it was not scanned by zeroing the folder.
        let empty = FileTree(rootName: "r", extensions: ["(no extension)"], reserveNodes: 8)
        empty.beginChildren(of: 0)
        empty.appendChild(name: Array("early".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        empty.appendChild(name: Array("f".utf8), isDirectory: false, size: 100, ext: 0, mtime: 0)
        empty.endChildren()
        empty.rollUp()
        empty.finalize()
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: 1, in: empty), .emptyFolder("early"))
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: 1, in: empty, partial: true), .unscanned("early"))
        XCTAssertEqual(TreemapEmptyState.unscanned("early").title, "early was not scanned")
        XCTAssertNil(TreemapEmptyState.state(zoomRoot: 0, in: empty, partial: true), "the scan root still draws what was scanned")
        XCTAssertNil(TreemapEmptyState.state(zoomRoot: 4, in: t, partial: true))
    }

    func testEmptyStates() async throws {
        let t = makeSelectionTree()
        t.finalize()
        XCTAssertNil(TreemapEmptyState.state(zoomRoot: 0, in: t))
        XCTAssertNil(TreemapEmptyState.state(zoomRoot: 4, in: t))
        // The zoom root's last item is trashed: stay there, show the empty state.
        _ = await t.mutationGate.mutate(t) { m in m.detach(6) }
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: 4, in: t), .emptyFolder("A1"))
        // The zoom root itself detached.
        _ = await t.mutationGate.mutate(t) { m in m.detach(4) }
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: 4, in: t), .gone)
        // Undo brings it back.
        _ = await t.mutationGate.mutate(t) { m in m.reattach(4) }
        _ = await t.mutationGate.mutate(t) { m in m.reattach(6) }
        XCTAssertNil(TreemapEmptyState.state(zoomRoot: 4, in: t))

        let zero = FileTree(rootName: "z", extensions: ["(no extension)"], reserveNodes: 8)
        zero.beginChildren(of: 0)
        zero.appendChild(name: Array("nothing".utf8), isDirectory: false, size: 0, ext: 0, mtime: 0)
        zero.endChildren()
        zero.rollUp()
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: 0, in: zero), .zeroByteRoot)
    }

    // MARK: Hover text

    func testHoverTextShowsRelativePathAndSize() {
        let t = makeSelectionTree()
        let f = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US"))
        let text = TreemapHoverText.text(for: TreemapHover(node: 6, kind: .file), in: t, formatter: f)
        XCTAssertTrue(text.hasPrefix("A/A1/deep.png · "), text)
        XCTAssertTrue(text.hasSuffix(f.string(for: 6, in: t)), text)
        XCTAssertEqual(TreemapHoverText.text(for: TreemapHover(node: 1, kind: .remainder), in: t, formatter: f), "A/ · smaller items")
    }

    // MARK: Render scheduler (P2-02)

    private func waitForFrame(_ r: TreemapRenderer, accepted: Int, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while r.acceptedCount < accepted && Date() < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }

    func testRendererShowsTheNewestRequestOnly() async {
        let (tree, _) = SyntheticTree.make(nodes: 50_000, seed: 3)
        tree.finalize()
        let r = TreemapRenderer()
        var shown: [TreemapRequest] = []
        r.onFrame = { f, _ in shown.append(f.request) }
        let first = TreemapRequest(root: 0, width: 900, height: 500)
        let second = TreemapRequest(root: 0, width: 800, height: 450)
        r.submit(tree: tree, request: first, reason: .initial)
        r.submit(tree: tree, request: second, reason: .resize)
        await waitForFrame(r, accepted: 1)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(shown, [second], "the older request is cancelled or discarded")
        XCTAssertFalse(r.needsRender(second, tree: tree))
        XCTAssertTrue(r.needsRender(first, tree: tree))
    }

    func testRendererDiscardsFramesFromAnOlderGenerationAndRerenders() async throws {
        let tree = makeSelectionTree()
        tree.finalize()
        let r = TreemapRenderer()
        let request = TreemapRequest(root: 0, width: 200, height: 100)
        r.submit(tree: tree, request: request, reason: .initial)
        await waitForFrame(r, accepted: 1)
        let old = try XCTUnwrap(r.frame)
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(7) }
        XCTAssertFalse(TreemapRenderer.isCurrent(old, gate: tree.mutationGate))
        XCTAssertTrue(r.needsRender(request, tree: tree), "the store changed: re-layout in place")
        r.submit(tree: tree, request: request, reason: .mutation)
        await waitForFrame(r, accepted: 2)
        let new = try XCTUnwrap(r.frame)
        XCTAssertTrue(TreemapRenderer.isCurrent(new, gate: tree.mutationGate))
        XCTAssertFalse(new.layout.rects.contains { $0.node == 7 })
    }

    func testRendererRetriesWhenAMutationCancelsTheRender() async throws {
        let (tree, _) = SyntheticTree.make(nodes: 300_000, seed: 9)
        tree.finalize()
        let victim = try XCTUnwrap(tree.sizeOrder!.sortedChildren(of: 0, in: tree).first { tree.isDirectory($0) })
        let r = TreemapRenderer()
        r.retryDelay = .milliseconds(1)
        let request = TreemapRequest(root: 0, width: 2400, height: 1400, minArea: 0.05)
        r.submit(tree: tree, request: request, reason: .initial)
        _ = await tree.mutationGate.mutate(tree) { m in m.detach(victim) }
        await waitForFrame(r, accepted: 1)
        let f = try XCTUnwrap(r.frame)
        XCTAssertTrue(TreemapRenderer.isCurrent(f, gate: tree.mutationGate), "only a frame of the new generation is shown")
        XCTAssertFalse(f.layout.rects.contains { $0.node == victim })
    }

    func testFirstFrameRendersFromTheRestoredZoomRoot() async throws {
        let scan = try LoadedScan()
        defer { scan.cleanUp() }
        let app = scan.app
        let tree = try XCTUnwrap(app.tree)
        app.zoomTreemap(to: try XCTUnwrap(tree.node(atPath: scan.root + "/A/A1")), origin: .command)
        let restore = app.captureRestore(from: tree)
        app.startScan(path: scan.root, restore: restore)
        scan.runToLoaded()
        let newTree = try XCTUnwrap(app.tree)
        XCTAssertEqual(newTree.path(of: app.selection.zoomRoot), scan.root + "/A/A1", "restored at finalize (P1-50)")
        // The view builds its request from the zoom root as of loaded.
        let r = TreemapRenderer()
        r.submit(tree: newTree, request: TreemapRequest(root: app.selection.zoomRoot, width: 120, height: 80), reason: .initial)
        await waitForFrame(r, accepted: 1)
        XCTAssertEqual(r.frame?.layout.root, app.selection.zoomRoot)
    }

    func testOutlineJobDeliversTheSelectionRectangle() async throws {
        let tree = makeSelectionTree()
        tree.finalize()
        let r = TreemapRenderer()
        r.submit(tree: tree, request: TreemapRequest(root: 0, width: 300, height: 200), reason: .initial)
        await waitForFrame(r, accepted: 1)
        let jobs = TreemapOverlayJobs()
        var got: TreemapOutline?
        var calls = 0
        jobs.outline(of: 7, in: r.frame, tree: tree, markerBelow: 6) { o in got = o; calls += 1 }
        let deadline = Date().addingTimeInterval(5)
        while calls == 0 && Date() < deadline { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(got?.node, 7)
        XCTAssertEqual(got.map { $0.box.w * $0.box.h } ?? 0, 300 * 200 * 400 / 1000, accuracy: 1e-6)
    }
}

/// A small real scan loaded through `AppState` (ticked by hand).
@MainActor
final class LoadedScan {
    let root: String
    let suite: String
    let app: AppState

    init() throws {
        let base = String(cString: realpath(NSTemporaryDirectory(), nil)!)
        root = base + "/mds-treemap-\(UUID().uuidString.prefix(8))"
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/A/A1", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/B", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/E", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/A/A1/deep.png", contents: Data(count: 50_000))
        fm.createFile(atPath: root + "/A/a.txt", contents: Data(count: 9_000))
        fm.createFile(atPath: root + "/B/b.jpg", contents: Data(count: 20_000))
        fm.createFile(atPath: root + "/x.txt", contents: Data(count: 100))
        suite = "mds-treemap-tests-\(UUID().uuidString)"
        var o = ScanOptions()
        o.nodeCapacity = 1 << 14
        app = AppState(defaults: UserDefaults(suiteName: suite)!,
                       probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in 0 },
                       scanOptions: o, usesTimer: false)
        app.startScan(path: root)
        runToLoaded()
    }

    func runToLoaded() {
        let deadline = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.finalizeNow()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(atPath: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }
}
