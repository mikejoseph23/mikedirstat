import AppKit

/// Keeps a huge table's accessibility children bounded (Milestone 15 carry-in: an
/// accessibility walk of a 9M item scan made the app quit). AppKit lists every row of an
/// `NSTableView` as a child, and asking a row that is off screen for its cells makes the cell
/// views, so a walk of "entire contents" built hundreds of thousands of views for the 20,000+
/// row extension list and for large expanded folders.
///
/// Children keep every non-row element and the rows on screen plus a margin. `AXRows`,
/// `AXRowCount` and `AXVisibleRows` are untouched, so VoiceOver still counts and reaches every
/// row (it scrolls by row).
enum AccessibleRows {
    /// Below this many rows nothing is filtered.
    static let unfilteredLimit = 500
    /// Rows kept above and below the visible ones.
    static let margin = 40

    /// The row range whose elements stay in the children list.
    static func keptRange(visible: Range<Int>, rowCount: Int) -> Range<Int> {
        guard rowCount > unfilteredLimit else { return 0 ..< rowCount }
        let lo = max(0, visible.lowerBound - margin), hi = min(rowCount, visible.upperBound + margin)
        return lo ..< max(lo, hi)
    }

    @MainActor
    static func children(of table: NSTableView, all: [Any]?) -> [Any]? {
        guard let all, table.numberOfRows > unfilteredLimit else { return all }
        let vis = table.rows(in: table.visibleRect)
        let kept = keptRange(visible: vis.location ..< vis.location + vis.length, rowCount: table.numberOfRows)
        // AppKit lists the row elements first, in row order (private `NSTableRow` objects that
        // do not adopt the Swift accessibility protocols, so they are told apart by type).
        var rowIndex = 0
        return all.filter { el in
            guard isRowElement(el) else { return true }
            defer { rowIndex += 1 }
            return kept.contains(rowIndex)
        }
    }

    static func isRowElement(_ el: Any) -> Bool {
        if el is NSTableRowView { return true }
        let name = String(describing: type(of: el))
        return name.hasSuffix("Row") || name.contains("RowMock") || name.contains("TableRow")
    }
}

/// The extension list's table (bounded accessibility children).
final class ExtensionTableView: NSTableView {
    override func accessibilityChildren() -> [Any]? {
        AccessibleRows.children(of: self, all: super.accessibilityChildren())
    }

    /// Remote clients (VoiceOver, System Events) reach the children through the attribute API.
    // Marked deprecated only so that calling the deprecated super raises no warning.
    @available(macOS, deprecated: 10.10)
    override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        let value = super.accessibilityAttributeValue(attribute)
        guard attribute == .children else { return value }
        let box = UncheckedAccessibilityValue(value: value)
        return MainActor.assumeIsolated { UncheckedAccessibilityValue(value: AccessibleRows.children(of: self, all: box.value as? [Any])) }.value
    }
}

/// Carries an accessibility value into the main-actor closure (accessibility runs on the main thread).
struct UncheckedAccessibilityValue: @unchecked Sendable {
    let value: Any?
}
