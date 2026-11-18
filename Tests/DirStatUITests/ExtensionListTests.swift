import AppKit
import DirStatCore
import XCTest
@testable import DirStatUI

/// root(0) ─ big(1) ─ f0.e0 … (files)
///         └ files with 14 distinct extensions plus one with none.
/// Extension `eK` (ID K) has K+1 files of 1000·(K+1) bytes each, so the ranking by bytes is
/// e13, e12, …, e0, and e0 and e1 fall outside the 12-color palette.
private func makeExtensionTree() -> (FileTree, [String: NodeID]) {
    let extNames = [""] + (0 ..< 14).map { "e\($0)" }
    let t = FileTree(rootName: "root", extensions: extNames, reserveNodes: 256)
    var ids: [String: NodeID] = [:]
    t.beginChildren(of: 0)
    var next: NodeID = 1
    func add(_ name: String, size: UInt64, ext: UInt16) {
        t.appendChild(name: Array(name.utf8), isDirectory: false, size: size, ext: ext, mtime: 0)
        ids[name] = next
        next += 1
    }
    for k in 0 ..< 14 {
        for j in 0 ... k { add("f\(j).e\(k)", size: UInt64(1000 * (k + 1)), ext: UInt16(k + 1)) }
    }
    add("README", size: 50, ext: 0)
    t.endChildren()
    t.rollUp()
    t.finalize()
    return (t, ids)
}

final class ExtensionListModelTests: XCTestCase {
    func testSnapshotRanksByBytesWithWholeScanTotals() throws {
        let (tree, _) = makeExtensionTree()
        let snap = try XCTUnwrap(ExtensionListSnapshot.build(tree: tree))
        XCTAssertEqual(snap.rows.count, 15)
        XCTAssertEqual(snap.rows.map(\.bytes), snap.rows.map(\.bytes).sorted(by: >))
        XCTAssertEqual(snap.rows.first?.name, "e13")
        XCTAssertEqual(snap.rows.first?.files, 14)
        XCTAssertEqual(snap.rows.last?.ext, ExtensionTable.none)
        XCTAssertEqual(snap.rows.last?.displayName, "(no extension)")
        XCTAssertEqual(snap.rows.first?.displayName, ".e13")
        XCTAssertEqual(snap.totalBytes, tree.size[0])
        XCTAssertEqual(snap.totalFiles, UInt64(tree.itemCount[0]))
        XCTAssertEqual(snap.rows.reduce(0) { $0 + $1.bytes }, snap.totalBytes)
    }

    func testSwatchColorsMatchTheTreemapPaletteAndOverflowIsGray() throws {
        let (tree, _) = makeExtensionTree()
        let palette = TreemapPalette(tree: tree).colors
        let snap = try XCTUnwrap(ExtensionListSnapshot.build(tree: tree))
        for row in snap.rows {
            XCTAssertEqual(row.color, palette[Int(row.ext)], "row \(row.name)")
            XCTAssertEqual(row.slot, tree.extensionStats!.paletteSlot[Int(row.ext)])
        }
        let own = snap.rows.filter(\.hasOwnColor)
        XCTAssertEqual(own.count, ExtensionStats.paletteSlotCount)
        XCTAssertEqual(Set(own.map(\.color)).count, ExtensionStats.paletteSlotCount, "top extensions get distinct colors")
        let others = snap.rows.filter { !$0.hasOwnColor }
        XCTAssertEqual(others.map(\.name).sorted(), ["", "e0", "e1"])
        for o in others { XCTAssertEqual(o.color, ExtensionSwatchColor.other) }
    }

    func testColorsAreFrozenAcrossDetachAndReattach() async throws {
        let (tree, ids) = makeExtensionTree()
        let before = try XCTUnwrap(ExtensionListSnapshot.build(tree: tree))
        // Trash most of e13 so the ranking shifts; colors must not.
        for j in 0 ..< 13 {
            let id = ids["f\(j).e13"]!
            _ = await tree.mutationGate.mutate(tree) { $0.detach(id) }
        }
        let after = try XCTUnwrap(ExtensionListSnapshot.build(tree: tree))
        XCTAssertNotEqual(after.rows.first?.name, "e13", "ranking moved")
        let colorBefore = Dictionary(uniqueKeysWithValues: before.rows.map { ($0.ext, $0.color) })
        for row in after.rows { XCTAssertEqual(row.color, colorBefore[row.ext], "color of \(row.name) changed") }
        XCTAssertEqual(after.totalBytes, tree.size[0])
    }

    func testSortingByEveryColumn() throws {
        let (tree, _) = makeExtensionTree()
        let rows = try XCTUnwrap(ExtensionListSnapshot.build(tree: tree)).rows
        let kind: (ExtensionRow) -> String = { $0.name.isEmpty ? "" : "Kind " + $0.name }

        let byNameAsc = ExtensionSorting.sorted(rows, by: .init(column: .name, ascending: true), kind: kind)
        XCTAssertEqual(byNameAsc.prefix(4).map(\.name), ["e0", "e1", "e2", "e3"], "natural order: e2 before e10")
        XCTAssertEqual(byNameAsc.last?.name, "", "no extension last")
        let byNameDesc = ExtensionSorting.sorted(rows, by: .init(column: .name, ascending: false), kind: kind)
        XCTAssertEqual(byNameDesc.first?.name, "e13")
        XCTAssertEqual(byNameDesc.last?.name, "", "no extension last either way")

        let byKind = ExtensionSorting.sorted(rows, by: .init(column: .kind, ascending: true), kind: kind)
        XCTAssertEqual(byKind.first?.name, "e0")

        let bytesAsc = ExtensionSorting.sorted(rows, by: .init(column: .bytes, ascending: true), kind: kind)
        XCTAssertEqual(bytesAsc.map(\.bytes), rows.map(\.bytes).sorted())
        let pctDesc = ExtensionSorting.sorted(rows, by: .init(column: .percent, ascending: false), kind: kind)
        XCTAssertEqual(pctDesc, ExtensionSorting.sorted(rows, by: .default, kind: kind))

        let filesDesc = ExtensionSorting.sorted(rows, by: .init(column: .files, ascending: false), kind: kind)
        XCTAssertEqual(filesDesc.first?.files, 14)
        XCTAssertEqual(filesDesc.map(\.files), rows.map(\.files).sorted(by: >))

        let byColor = ExtensionSorting.sorted(rows, by: .init(column: .color, ascending: true), kind: kind)
        XCTAssertEqual(byColor.map(\.slot), rows.map(\.slot).sorted())
        // Ties within the shared gray slot fall back to bytes descending.
        let grays = byColor.filter { !$0.hasOwnColor }
        XCTAssertEqual(grays.map(\.bytes), grays.map(\.bytes).sorted(by: >))
    }

    func testPercentText() {
        XCTAssertEqual(ExtensionText.percent(0), "0%")
        XCTAssertEqual(ExtensionText.percent(1), "100%")
        XCTAssertEqual(ExtensionText.percent(0.123_4), "12.3%")
        XCTAssertEqual(ExtensionText.percent(0.999_9), "100%")
        XCTAssertEqual(ExtensionText.percent(0.000_4), "<0.1%")
        XCTAssertEqual(ExtensionText.percent(0.000_5), "0.1%")
        XCTAssertEqual(ExtensionText.percent(0.5, decimalSeparator: ","), "50,0%")
    }

    func testKindText() {
        XCTAssertEqual(ExtensionText.kind(forExtension: ""), "")
        XCTAssertEqual(ExtensionText.kind(forExtension: "jpg"), "JPEG image")
        XCTAssertEqual(ExtensionText.kind(forExtension: "plist").first, "P", "first letter capitalized")
        XCTAssertEqual(ExtensionText.kind(forExtension: "zzqq"), "ZZQQ file", "unknown to the system")
    }
}

@MainActor
final class ExtensionTableControllerTests: XCTestCase {
    private var tree: FileTree!
    private var ids: [String: NodeID]!
    private var selection: SelectionModel!
    private var controller: ExtensionTableController!

    override func setUp() async throws {
        (tree, ids) = makeExtensionTree()
        selection = SelectionModel()
        selection.reset(tree: tree)
        controller = ExtensionTableController(selection: selection)
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 420, height: 120)
        refresh()
    }

    private func refresh() {
        controller.update(tree: tree, revision: tree.revision, formatter: SizeFormatter(),
                          highlighted: selection.highlightedExtension, passive: selection.passiveExtension)
    }

    private func ext(_ name: String) -> UInt16 { tree.extensionTable.id(of: name)! }

    func testClickTogglesHighlightAndMirrorsTableSelection() throws {
        XCTAssertEqual(controller.tableView.numberOfRows, 15)
        controller.handleClick(row: 2)
        let e = controller.rows[2].ext
        XCTAssertEqual(selection.highlightedExtension, e)
        XCTAssertEqual(selection.lastChange.origin, .extensionList)
        XCTAssertEqual(controller.tableView.selectedRow, 2)
        XCTAssertNil(selection.selected, "highlight never selects a node")

        controller.handleClick(row: 2)
        XCTAssertNil(selection.highlightedExtension, "second click clears")
        XCTAssertEqual(controller.tableView.selectedRow, -1)

        controller.handleClick(row: 4)
        controller.handleClick(row: -1)
        XCTAssertNil(selection.highlightedExtension, "click on empty space clears")
    }

    func testEscapeClearsHighlightAndTableFollows() {
        let app = AppState(defaults: UserDefaults(suiteName: "ExtensionListTests.\(UUID())")!, usesTimer: false)
        app.selection.reset(tree: tree)
        let c = ExtensionTableController(selection: app.selection)
        c.update(tree: tree, revision: tree.revision, formatter: SizeFormatter(), highlighted: nil, passive: nil)
        c.handleClick(row: 0)
        XCTAssertNotNil(app.selection.highlightedExtension)
        XCTAssertTrue(app.handleEscape())
        XCTAssertNil(app.selection.highlightedExtension)
        c.update(tree: tree, revision: tree.revision, formatter: SizeFormatter(),
                 highlighted: app.selection.highlightedExtension, passive: nil)
        XCTAssertEqual(c.tableView.selectedRow, -1)
    }

    func testSelectingAFileMarksItsRowPassivelyOnly() throws {
        controller.handleClick(row: 0) // highlight e13
        let highlighted = selection.highlightedExtension
        let file = ids["f0.e2"]!
        selection.select(file, origin: .tree)
        refresh()
        XCTAssertEqual(controller.passive, ext("e2"))
        XCTAssertEqual(selection.highlightedExtension, highlighted, "passive marker never sets the highlight")
        XCTAssertEqual(controller.tableView.selectedRow, 0, "list's own selection unchanged")
        XCTAssertEqual(selection.selected, file, "node selection kept")
        // Scrolled into view.
        let r = try XCTUnwrap(controller.row(of: ext("e2")))
        let visible = controller.tableView.rows(in: controller.tableView.visibleRect)
        XCTAssertTrue(visible.contains(r), "row \(r) not in visible range \(visible)")

        selection.select(0, origin: .tree) // a folder: no marker
        refresh()
        XCTAssertNil(controller.passive)
    }

    func testListIgnoresTreemapZoom() {
        let before = controller.rows
        selection.select(ids["f0.e5"]!, origin: .treemap)
        selection.zoom(to: 0, origin: .treemap)
        refresh()
        XCTAssertEqual(controller.rows, before)
        XCTAssertEqual(controller.snapshot.totalBytes, tree.size[0])
    }

    func testSortKeepsHighlightSelected() {
        controller.handleClick(row: 3)
        let e = selection.highlightedExtension
        controller.setSort(.init(column: .name, ascending: true))
        XCTAssertEqual(controller.rows.first?.name, "e0")
        XCTAssertEqual(controller.tableView.selectedRow, controller.row(of: e))
        XCTAssertEqual(selection.highlightedExtension, e)
    }

    func testCellTextUsesTheSharedFormatter() throws {
        let row = controller.rows[0] // e13: 14 files of 14,000 bytes
        XCTAssertEqual(controller.text(.bytes, row), SizeFormatter().string(196_000))
        XCTAssertEqual(controller.text(.files, row), "14")
        XCTAssertEqual(controller.text(.name, row), ".e13")
        controller.update(tree: tree, revision: tree.revision, formatter: SizeFormatter(units: .binary),
                          highlighted: nil, passive: nil)
        XCTAssertEqual(controller.text(.bytes, row), SizeFormatter(units: .binary).string(196_000))
    }

    func testTrashingLastFileOfHighlightedExtensionRemovesRowAndClearsHighlight() async throws {
        let e0 = ext("e0") // a single file, f0.e0
        let r = try XCTUnwrap(controller.row(of: e0))
        controller.handleClick(row: r)
        XCTAssertEqual(selection.highlightedExtension, e0)

        let file = ids["f0.e0"]!
        _ = await tree.mutationGate.mutate(tree) { $0.detach(file) }
        XCTAssertTrue(ExtensionHighlight.reconcile(selection, tree: tree))
        refresh()
        XCTAssertNil(selection.highlightedExtension)
        XCTAssertNil(controller.row(of: e0), "row gone")
        XCTAssertEqual(controller.tableView.numberOfRows, 14)
        XCTAssertEqual(controller.tableView.selectedRow, -1)

        // Undo: the row comes back, the highlight does not.
        _ = await tree.mutationGate.mutate(tree) { $0.reattach(file) }
        XCTAssertFalse(ExtensionHighlight.reconcile(selection, tree: tree))
        refresh()
        XCTAssertNotNil(controller.row(of: e0))
        XCTAssertEqual(controller.tableView.numberOfRows, 15)
        XCTAssertNil(selection.highlightedExtension)
    }

    func testTrashingSomeFilesKeepsHighlightAndUpdatesNumbers() async throws {
        let e5 = ext("e5")
        controller.handleClick(row: try XCTUnwrap(controller.row(of: e5)))
        let file = ids["f0.e5"]!
        _ = await tree.mutationGate.mutate(tree) { $0.detach(file) }
        XCTAssertFalse(ExtensionHighlight.reconcile(selection, tree: tree))
        refresh()
        let row = try XCTUnwrap(controller.row(of: e5).map { controller.rows[$0] })
        XCTAssertEqual(row.files, 5)
        XCTAssertEqual(row.bytes, 5 * 6000)
        XCTAssertEqual(selection.highlightedExtension, e5)
        XCTAssertEqual(controller.tableView.selectedRow, controller.row(of: e5))
    }

    func testANewTreeRebuildsTheList() {
        controller.handleClick(row: 0)
        let t2 = FileTree(rootName: "r2", extensions: ["", "a"], reserveNodes: 8)
        t2.beginChildren(of: 0)
        t2.appendChild(name: Array("x.a".utf8), isDirectory: false, size: 10, ext: 1, mtime: 0)
        t2.endChildren()
        t2.rollUp()
        t2.finalize()
        selection.reset(tree: t2)
        controller.update(tree: t2, revision: t2.revision, formatter: SizeFormatter(), highlighted: nil, passive: nil)
        XCTAssertEqual(controller.rows.map(\.name), ["a"])
        XCTAssertEqual(controller.tableView.selectedRow, -1)
    }
}
