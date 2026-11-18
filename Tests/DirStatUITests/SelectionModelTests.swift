import DirStatCore
import XCTest
@testable import DirStatUI

/// root(0) ─ A(1) ─ A1(4) ─ deep.png(6)
///         │      └ a.txt(5)
///         ├ B(2) ─ b.jpg(7)
///         └ x.txt(3)
func makeSelectionTree() -> FileTree {
    let t = FileTree(rootName: "root", extensions: ["(no extension)", "txt", "png", "jpg"], reserveNodes: 64)
    t.beginChildren(of: 0)
    t.appendChild(name: Array("A".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
    t.appendChild(name: Array("B".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
    t.appendChild(name: Array("x.txt".utf8), isDirectory: false, size: 100, ext: 1, mtime: 0)
    t.endChildren()
    t.beginChildren(of: 1)
    t.appendChild(name: Array("A1".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
    t.appendChild(name: Array("a.txt".utf8), isDirectory: false, size: 200, ext: 1, mtime: 0)
    t.endChildren()
    t.beginChildren(of: 4)
    t.appendChild(name: Array("deep.png".utf8), isDirectory: false, size: 300, ext: 2, mtime: 0)
    t.endChildren()
    t.beginChildren(of: 2)
    t.appendChild(name: Array("b.jpg".utf8), isDirectory: false, size: 400, ext: 3, mtime: 0)
    t.endChildren()
    t.rollUp()
    return t
}

@MainActor
final class SelectionModelTests: XCTestCase {
    private var tree: FileTree!
    private var model: SelectionModel!

    override func setUp() async throws {
        tree = makeSelectionTree()
        model = SelectionModel()
        model.reset(tree: tree)
    }

    func testTreeShapeAssumptions() {
        XCTAssertEqual(tree.name(4), "A1")
        XCTAssertEqual(tree.name(6), "deep.png")
        XCTAssertEqual(tree.name(7), "b.jpg")
        XCTAssertEqual(tree.parent[6], 4)
    }

    // MARK: Zoom rule (P1-14, P2-11)

    func testSelectionInsideZoomKeepsZoom() {
        model.zoom(to: 4, origin: .treemap)
        model.select(6, origin: .tree)
        XCTAssertEqual(model.zoomRoot, 4)
        XCTAssertEqual(model.selected, 6)
    }

    func testSelectionOutsideWidensToCommonAncestor() {
        model.zoom(to: 4, origin: .treemap)
        model.select(5, origin: .tree) // a.txt, sibling of A1 under A
        XCTAssertEqual(model.zoomRoot, 1)
        model.zoom(to: 4, origin: .treemap)
        model.select(7, origin: .tree) // b.jpg under B: common ancestor is the root
        XCTAssertEqual(model.zoomRoot, 0)
    }

    func testSelectingAnAncestorWidensToIt() {
        model.zoom(to: 4, origin: .treemap)
        model.select(1, origin: .tree)
        XCTAssertEqual(model.zoomRoot, 1)
        model.zoom(to: 4, origin: .treemap)
        model.select(0, origin: .tree)
        XCTAssertEqual(model.zoomRoot, 0)
    }

    func testSelectingTheZoomRootKeepsZoom() {
        model.zoom(to: 4, origin: .treemap)
        model.select(4, origin: .tree)
        XCTAssertEqual(model.zoomRoot, 4)
    }

    func testWidenedZoomPureFunction() {
        XCTAssertEqual(SelectionModel.widenedZoom(zoomRoot: 0, selection: 7, in: tree), 0)
        XCTAssertEqual(SelectionModel.widenedZoom(zoomRoot: 4, selection: 6, in: tree), 4)
        XCTAssertEqual(SelectionModel.widenedZoom(zoomRoot: 4, selection: 3, in: tree), 0)
        XCTAssertEqual(SelectionModel.widenedZoom(zoomRoot: 4, selection: 5, in: tree), 1)
        XCTAssertEqual(SelectionModel.widenedZoom(zoomRoot: 2, selection: 6, in: tree), 0)
    }

    func testHighlightNeverChangesZoomOrSelection() {
        model.zoom(to: 4, origin: .treemap)
        model.select(6, origin: .tree)
        model.setHighlight(3, origin: .extensionList) // jpg: no tile inside the zoom
        XCTAssertEqual(model.zoomRoot, 4)
        XCTAssertEqual(model.selected, 6)
        model.setHighlight(nil, origin: .shell)
        XCTAssertEqual(model.zoomRoot, 4)
    }

    func testZoomOutAndReset() {
        model.zoom(to: 6, origin: .command) // a file: refused
        XCTAssertEqual(model.zoomRoot, 0)
        model.zoom(to: 4, origin: .command)
        model.zoomOut(origin: .command)
        XCTAssertEqual(model.zoomRoot, 1)
        model.zoomOut(origin: .command)
        XCTAssertEqual(model.zoomRoot, 0)
        model.zoomOut(origin: .command)
        XCTAssertEqual(model.zoomRoot, 0)
        model.zoom(to: 4, origin: .command)
        model.resetZoom(origin: .command)
        XCTAssertEqual(model.zoomRoot, 0)
        XCTAssertFalse(model.isZoomed)
    }

    // MARK: Two extension states (P1-54)

    func testPassiveMarkerIsDerivedAndNeverSetsHighlight() {
        model.select(6, origin: .treemap)
        XCTAssertEqual(model.passiveExtension, 2)
        XCTAssertNil(model.highlightedExtension)
        model.select(1, origin: .tree) // a folder: no marker
        XCTAssertNil(model.passiveExtension)
        model.select(nil, origin: .tree)
        XCTAssertNil(model.passiveExtension)
        XCTAssertNil(model.highlightedExtension)
    }

    func testHighlightToggleAndPassiveMarkerAreIndependent() {
        model.select(5, origin: .tree)
        model.toggleHighlight(3, origin: .extensionList)
        XCTAssertEqual(model.highlightedExtension, 3)
        XCTAssertEqual(model.passiveExtension, 1)
        model.toggleHighlight(3, origin: .extensionList)
        XCTAssertNil(model.highlightedExtension)
        XCTAssertEqual(model.selected, 5, "clearing the highlight keeps the node selection")
    }

    // MARK: Origin tracking (P1-27)

    func testChangesCarryOriginAndSerial() {
        let s0 = model.lastChange.serial
        model.select(6, origin: .treemap)
        XCTAssertEqual(model.lastChange.kind, .selection)
        XCTAssertEqual(model.lastChange.origin, .treemap)
        XCTAssertEqual(model.lastChange.serial, s0 + 1)
        model.setHighlight(1, origin: .extensionList)
        XCTAssertEqual(model.lastChange.kind, .highlight)
        XCTAssertEqual(model.lastChange.origin, .extensionList)
        model.zoom(to: 4, origin: .treemap)
        XCTAssertEqual(model.lastChange.kind, .zoom)
        XCTAssertEqual(model.lastChange.serial, s0 + 3)
    }

    func testEchoedWritesAreNoOps() {
        model.select(6, origin: .tree)
        let serial = model.lastChange.serial
        // The tree echoes back the selection the treemap made: nothing changes.
        model.select(6, origin: .treemap)
        model.setHighlight(nil, origin: .extensionList)
        model.zoom(to: 0, origin: .treemap)
        XCTAssertEqual(model.lastChange.serial, serial)
        XCTAssertEqual(model.lastChange.origin, .tree)
    }

    func testResetClearsEverything() {
        model.zoom(to: 4, origin: .treemap)
        model.select(6, origin: .tree)
        model.setHighlight(2, origin: .extensionList)
        model.reset(tree: nil)
        XCTAssertNil(model.selected)
        XCTAssertNil(model.highlightedExtension)
        XCTAssertEqual(model.zoomRoot, 0)
        XCTAssertEqual(model.lastChange.kind, .reset)
        XCTAssertNil(model.tree)
    }
}
