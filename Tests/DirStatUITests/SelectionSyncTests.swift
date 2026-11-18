import AppKit
import DirStatCore
import QuartzCore
import XCTest
@testable import DirStatUI

/// Milestone 12: the three panes (tree, treemap, extension list) wired to one `AppState`, the
/// way the shell wires them, and driven through clicks. Checks tree to treemap, treemap to
/// tree, the extension highlight, the passive marker, and that nothing echoes (P1-54, P1-27).
@MainActor
final class SelectionSyncTests: XCTestCase {
    private var scan: LoadedScan!
    private var app: AppState!
    private var tree: FileTree!
    private var window: NSWindow!
    private var treemap: TreemapNSView!
    private var paneModel: TreemapPaneModel!
    private var treeController: TreeOutlineController!
    private var extensions: ExtensionTableController!
    private var tick: UInt64 = 0

    override func setUp() async throws {
        scan = try LoadedScan()
        app = scan.app
        tree = try XCTUnwrap(app.tree)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 700), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = window.contentView!

        paneModel = TreemapPaneModel()
        treemap = TreemapNSView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        treemap.app = app
        treemap.model = paneModel
        content.addSubview(treemap)

        treeController = TreeOutlineController(app: app)
        let scroll = treeController.makeView()
        scroll.frame = NSRect(x: 0, y: 300, width: 300, height: 400)
        content.addSubview(scroll)

        extensions = ExtensionTableController(selection: app.selection)
        extensions.scrollView.frame = NSRect(x: 300, y: 300, width: 300, height: 400)
        content.addSubview(extensions.scrollView)

        sync()
        try await waitUntil("first frame") { self.paneModel.hasFrame }
    }

    override func tearDown() async throws {
        treemap.tearDown()
        window.close()
        scan.cleanUp()
    }

    // MARK: Driving the panes

    /// What the SwiftUI side does when `AppState` changes: hand every pane its inputs.
    private func sync() {
        tick += 1
        treeController.update(TreeInputs(treeID: ObjectIdentifier(tree), tick: tick, state: app.state,
                                         selectionSerial: app.selection.lastChange.serial, zoomRoot: app.selection.zoomRoot,
                                         formatter: SizeFormatter(locale: Locale(identifier: "en_US")), access: .granted))
        treemap.apply(TreemapInputs(tree: ObjectIdentifier(tree), isLoaded: app.state.isLoaded, zoomRoot: app.selection.zoomRoot,
                                    selected: app.selection.selected, highlight: app.selection.highlightedExtension,
                                    refreshTick: app.refreshTick))
        extensions.update(tree: tree, revision: tree.revision, formatter: SizeFormatter(), highlighted: app.selection.highlightedExtension,
                          passive: app.selection.passiveExtension)
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func node(_ rel: String) throws -> NodeID {
        try XCTUnwrap(tree.node(atPath: scan.root + "/" + rel), rel)
    }

    private var scale: CGFloat { window.backingScaleFactor }

    /// The treemap's overlay layers: content > [image, contains, lit, outline outer, outline inner].
    private var overlays: (contains: CALayer, lit: CALayer, outline: CAShapeLayer) {
        let content = treemap.layer!.sublayers!.first!
        let s = content.sublayers!
        return (s[1], s[2], s[3] as! CAShapeLayer)
    }

    /// The exact rectangle of a node in the treemap, in view points (origin bottom left).
    private func viewRect(of id: NodeID, zoomRoot: NodeID = 0) throws -> CGRect {
        let w = Int((treemap.bounds.width * scale).rounded()), h = Int((treemap.bounds.height * scale).rounded())
        let box = try XCTUnwrap(SquarifiedLayout.exactRect(tree: tree, order: try XCTUnwrap(tree.sizeOrder), root: zoomRoot,
                                                            width: w, height: h, node: id))
        let x = box.x / Double(scale), y = box.y / Double(scale), bw = box.w / Double(scale), bh = box.h / Double(scale)
        return CGRect(x: x, y: Double(treemap.bounds.height) - y - bh, width: bw, height: bh)
    }

    private func click(_ point: CGPoint, count: Int = 1) {
        let inWindow = treemap.convert(point, to: nil)
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: inWindow, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        treemap.mouseDown(with: event)
    }

    private func clickTile(of id: NodeID, count: Int = 1) throws {
        let r = try viewRect(of: id, zoomRoot: app.selection.zoomRoot)
        click(CGPoint(x: r.midX, y: r.midY), count: count)
    }

    private func outlineRect() -> CGRect? { overlays.outline.path?.boundingBox }

    private func settle() async throws {
        // Overlay jobs run off the main thread and report back on it.
        try await Task.sleep(for: .milliseconds(120))
    }

    private func selectInTree(_ id: NodeID) throws {
        let outline = try XCTUnwrap(treeController.outline)
        let row = outline.row(forItem: treeController.model.item(id))
        XCTAssertGreaterThanOrEqual(row, 0, "row for node \(id) is not visible in the tree")
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    // MARK: Tests

    func testTreemapClickSelectsInTheTreeAndMarksTheExtensionPassively() async throws {
        let deep = try node("A/A1/deep.png")
        let png = tree.ext[Int(deep)]
        try clickTile(of: deep)
        XCTAssertEqual(app.selection.selected, deep)
        XCTAssertEqual(app.selection.lastChange.origin, .treemap)
        let serial = app.selection.lastChange.serial
        sync()
        try await settle()

        // Tree: ancestors expanded, row selected, no echo.
        let outline = try XCTUnwrap(treeController.outline)
        XCTAssertEqual(outline.selectedRow, outline.row(forItem: treeController.model.item(deep)))
        XCTAssertTrue(outline.isItemExpanded(treeController.model.item(try node("A"))))
        XCTAssertTrue(outline.isItemExpanded(treeController.model.item(try node("A/A1"))))
        // Treemap: outlined exactly on the tile.
        let expected = try viewRect(of: deep)
        let got = try XCTUnwrap(outlineRect())
        XCTAssertEqual(got.midX, expected.midX, accuracy: 1.5)
        XCTAssertEqual(got.midY, expected.midY, accuracy: 1.5)
        XCTAssertEqual(got.width, expected.width, accuracy: 3)
        // Extension list: passive marker on the png row only, highlight untouched, nothing lit.
        XCTAssertEqual(extensions.passive, png)
        XCTAssertNil(app.selection.highlightedExtension)
        XCTAssertEqual(extensions.tableView.selectedRow, -1)
        XCTAssertNil(overlays.lit.contents, "selecting a file never lights up the treemap (P1-54)")
        XCTAssertNil(overlays.contains.contents)
        // No feedback loop: refreshing every pane again writes nothing.
        for _ in 0 ..< 3 { sync(); try await settle() }
        XCTAssertEqual(app.selection.lastChange.serial, serial)
        XCTAssertEqual(app.selection.lastChange.origin, .treemap)
    }

    func testTreeSelectionMovesTheTreemapOutlineAndTheMarker() async throws {
        let bjpg = try node("B/b.jpg")
        let folderA = try node("A")
        sync()
        // Make the file's row visible, then select it in the tree.
        app.selection.select(bjpg, origin: .command)
        sync()
        let serial0 = app.selection.lastChange.serial
        app.selection.select(nil, origin: .command)
        sync()
        try selectInTree(bjpg)
        XCTAssertEqual(app.selection.selected, bjpg)
        XCTAssertEqual(app.selection.lastChange.origin, .tree)
        XCTAssertEqual(app.selection.lastChange.serial, serial0 + 2, "one write for the command clear and one for the tree click")
        let serial = app.selection.lastChange.serial
        sync()
        try await settle()
        let expected = try viewRect(of: bjpg)
        let got = try XCTUnwrap(outlineRect())
        XCTAssertEqual(got.midX, expected.midX, accuracy: 1.5)
        XCTAssertEqual(got.height, expected.height, accuracy: 3)
        XCTAssertEqual(extensions.passive, tree.ext[Int(bjpg)])

        // A folder: its whole region is outlined, and the passive marker goes away.
        try selectInTree(folderA)
        sync()
        try await settle()
        let region = try viewRect(of: folderA)
        let outlined = try XCTUnwrap(outlineRect())
        XCTAssertEqual(outlined.width, region.width, accuracy: 3)
        XCTAssertEqual(outlined.height, region.height, accuracy: 3)
        XCTAssertNil(extensions.passive)
        XCTAssertEqual(app.selection.lastChange.serial, serial + 1)
        for _ in 0 ..< 3 { sync(); try await settle() }
        XCTAssertEqual(app.selection.lastChange.serial, serial + 1, "no echo from any pane")
    }

    func testExtensionClickLightsTilesOnlyAndEscapeClearsIt() async throws {
        let deep = try node("A/A1/deep.png")
        let txt = tree.ext[Int(try node("x.txt"))]
        try clickTile(of: deep)
        sync()
        let selected = app.selection.selected
        let zoom = app.selection.zoomRoot

        let row = try XCTUnwrap(extensions.row(of: txt))
        extensions.handleClick(row: row)
        XCTAssertEqual(app.selection.highlightedExtension, txt)
        XCTAssertEqual(app.selection.lastChange.origin, .extensionList)
        XCTAssertEqual(app.selection.selected, selected, "the highlight never changes the node selection")
        XCTAssertEqual(app.selection.zoomRoot, zoom, "or the zoom")
        let serial = app.selection.lastChange.serial
        sync()
        try await waitUntil("lit overlay") { self.overlays.lit.contents != nil }
        XCTAssertEqual(extensions.passive, tree.ext[Int(deep)], "the passive marker still follows the selected file")
        XCTAssertNotNil(overlays.outline.path, "the selection outline stays")
        for _ in 0 ..< 3 { sync() }
        XCTAssertEqual(app.selection.lastChange.serial, serial)

        XCTAssertTrue(app.handleEscape())
        XCTAssertNil(app.selection.highlightedExtension)
        XCTAssertEqual(app.selection.selected, selected, "Escape clears the highlight only")
        sync()
        try await waitUntil("lit overlay cleared") { self.overlays.lit.contents == nil }
        XCTAssertEqual(extensions.tableView.selectedRow, -1)
        XCTAssertFalse(app.handleEscape(), "nothing left to clear")
    }

    func testZoomWidensForAnOutsideSelectionAndTheListStaysPut() async throws {
        let a1 = try node("A/A1")
        let deep = try node("A/A1/deep.png")
        let bjpg = try node("B/b.jpg")
        let rowsBefore = extensions.rows

        // Double-click a tile: first click selects, second drills one level.
        try clickTile(of: deep)
        try clickTile(of: deep, count: 2)
        XCTAssertEqual(app.selection.zoomRoot, try node("A"), "one level, not straight to A1")
        XCTAssertEqual(app.selection.selected, deep)
        sync()
        try await waitUntil("zoomed frame") { self.outlineRect().map { $0.width > 100 } ?? false }
        // Double-click again: one more level.
        try clickTile(of: deep, count: 2)
        XCTAssertEqual(app.selection.zoomRoot, a1)
        sync()
        try await settle()
        try clickTile(of: deep, count: 2)
        XCTAssertEqual(app.selection.zoomRoot, a1, "a file directly in the zoom root: nothing happens")

        // Highlight while zoomed: the list does not change.
        let png = tree.ext[Int(deep)]
        extensions.handleClick(row: try XCTUnwrap(extensions.row(of: png)))
        sync()
        XCTAssertEqual(extensions.rows, rowsBefore, "list numbers and colors are whole-scan, whatever the zoom")
        let zoomBeforeOutside = app.selection.zoomRoot
        XCTAssertNotEqual(zoomBeforeOutside, 0)

        // Select a file elsewhere in the tree: the zoom widens just enough, the highlight stays.
        app.selection.select(bjpg, origin: .tree)
        sync()
        XCTAssertEqual(app.selection.zoomRoot, 0, "common ancestor of the zoom root and b.jpg is the scan root")
        XCTAssertEqual(app.selection.highlightedExtension, png)
        let expected = try viewRect(of: bjpg)
        try await waitUntil("outline in the widened view") {
            self.outlineRect().map { abs($0.midX - expected.midX) < 2 && abs($0.midY - expected.midY) < 2 } ?? false
        }
        XCTAssertEqual(extensions.rows, rowsBefore)
    }
}
