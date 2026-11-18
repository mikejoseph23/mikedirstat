import AppKit
@testable import DirStatUI
import XCTest

/// The Milestone 9 quit: an accessibility walk of a large scan. Table children stay bounded
/// (rows on screen plus a margin) on both accessibility paths; the row count is untouched.
@MainActor
final class AccessibleRowsTests: XCTestCase, NSTableViewDataSource, NSTableViewDelegate {
    private var rowCount = 2000

    func numberOfRows(in tableView: NSTableView) -> Int { rowCount }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? { NSTextField(labelWithString: "\(row)") }

    private func makeTable() -> (NSTableView, NSWindow) {
        let t = ExtensionTableView()
        t.addTableColumn(NSTableColumn(identifier: .init("a")))
        t.dataSource = self
        t.delegate = self
        let s = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        s.documentView = t
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = s
        t.reloadData()
        s.layoutSubtreeIfNeeded()
        return (t, w)
    }

    @available(macOS, deprecated: 10.10)
    func testHugeTableChildrenAreBoundedOnBothPaths() {
        let (t, w) = makeTable()
        let modern = t.accessibilityChildren() ?? []
        XCTAssertLessThan(modern.count, 200, "rows on screen plus a margin, columns and header")
        XCTAssertGreaterThan(modern.count, 10)
        XCTAssertEqual((t.accessibilityAttributeValue(.children) as? [Any])?.count, modern.count, "remote clients see the same")
        XCTAssertEqual(t.accessibilityRows()?.count, 2000, "VoiceOver still counts every row")
        w.close()
    }

    func testSmallTablesAreUntouched() {
        rowCount = 30
        let (t, w) = makeTable()
        XCTAssertGreaterThanOrEqual(t.accessibilityChildren()?.count ?? 0, 30)
        XCTAssertEqual(AccessibleRows.keptRange(visible: 100 ..< 120, rowCount: 400), 0 ..< 400)
        XCTAssertEqual(AccessibleRows.keptRange(visible: 100 ..< 120, rowCount: 5000), 60 ..< 160)
        XCTAssertEqual(AccessibleRows.keptRange(visible: 4990 ..< 5000, rowCount: 5000), 4950 ..< 5000)
        w.close()
    }
}
