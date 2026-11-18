import AppKit
import DirStatCore

/// Drives the extension list's `NSTableView` (smooth with tens of thousands of rows: a home
/// folder has 20,000+ extensions).
///
/// - The rows are built once from the final `ExtensionStats` and rebuilt only when the tree
///   changes (a new tree, or a detach or reattach bumping `FileTree.revision`, P1-55).
/// - The table's own selection mirrors `SelectionModel.highlightedExtension`. A click sets the
///   highlight; a click on the highlighted row, a click on empty space, or Escape (routed by the
///   shell) clears it. Arrow keys and type-select move it (P2-14).
/// - The selected file's extension gets a passive marker and is scrolled into view; that never
///   touches the highlight, the table selection or the node selection (P1-54).
/// - Totals are whole-scan; the treemap zoom is ignored (P1-15).
@MainActor
final class ExtensionTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let selection: SelectionModel
    let tableView: NSTableView
    let scrollView: NSScrollView

    /// Rows in display order.
    private(set) var rows: [ExtensionRow] = []
    private(set) var snapshot = ExtensionListSnapshot.empty
    private(set) var sort = ExtensionSort.default
    private(set) var passive: UInt16?
    private var rowOfExt: [UInt16: Int] = [:]
    private var formatter = SizeFormatter()
    private let kinds = ExtensionKindCache()
    private weak var tree: FileTree?
    private var revision: UInt64 = .max
    /// True while the controller itself changes the table selection.
    private var syncing = false

    static let rowHeight: CGFloat = 20
    static let fontSize: CGFloat = 12

    init(selection: SelectionModel) {
        self.selection = selection
        tableView = NSTableView()
        scrollView = ExtensionScrollView()
        super.init()
        configure()
    }

    // MARK: Setup

    private func configure() {
        let t = tableView
        t.style = .fullWidth
        t.rowSizeStyle = .custom
        t.rowHeight = Self.rowHeight
        t.intercellSpacing = NSSize(width: 6, height: 0)
        t.usesAlternatingRowBackgroundColors = true
        t.gridStyleMask = []
        t.allowsMultipleSelection = false
        t.allowsEmptySelection = true
        t.allowsColumnReordering = false
        t.allowsTypeSelect = true
        t.focusRingType = .none
        t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        t.headerView = NSTableHeaderView()
        for col in ExtensionColumn.allCases { t.addTableColumn(Self.makeColumn(col)) }
        t.sortDescriptors = [Self.descriptor(ExtensionSort.default)]
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.action = #selector(rowClicked(_:))
        t.setAccessibilityLabel("File types")

        scrollView.documentView = t
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
    }

    private static func makeColumn(_ c: ExtensionColumn) -> NSTableColumn {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
        col.title = c.title
        col.sortDescriptorPrototype = NSSortDescriptor(key: c.rawValue, ascending: c.defaultAscending)
        let numeric = c == .bytes || c == .percent || c == .files
        if numeric { col.headerCell.alignment = .right }
        switch c {
        case .color:
            col.width = 18; col.minWidth = 18; col.maxWidth = 18
            col.resizingMask = []
            col.headerToolTip = "Color in the treemap"
        case .name:
            col.width = 92; col.minWidth = 48; col.maxWidth = 240
            col.resizingMask = .userResizingMask
        case .kind:
            col.width = 140; col.minWidth = 40; col.maxWidth = 10_000
            col.resizingMask = [.autoresizingMask, .userResizingMask]
            col.headerToolTip = "The kind of file, as macOS describes it"
        case .bytes:
            col.width = 70; col.minWidth = 60; col.maxWidth = 140
            col.resizingMask = .userResizingMask
        case .percent:
            col.width = 60; col.minWidth = 48; col.maxWidth = 120
            col.resizingMask = .userResizingMask
            col.headerToolTip = "Share of everything scanned"
        case .files:
            col.width = 68; col.minWidth = 56; col.maxWidth = 140
            col.resizingMask = .userResizingMask
        }
        return col
    }

    static func descriptor(_ s: ExtensionSort) -> NSSortDescriptor {
        NSSortDescriptor(key: s.column.rawValue, ascending: s.ascending)
    }

    // MARK: Updates from SwiftUI

    /// Applies the current state. Cheap when nothing changed; rebuilds the rows only when the
    /// tree or its revision changed.
    func update(tree: FileTree, revision: UInt64, formatter: SizeFormatter, highlighted: UInt16?, passive: UInt16?) {
        var reload = false
        if tree !== self.tree || revision != self.revision {
            if tree !== self.tree { kinds.removeAll() }
            self.tree = tree
            self.revision = revision
            snapshot = ExtensionListSnapshot.build(tree: tree) ?? .empty
            applySort()
            reload = true
        }
        if formatter != self.formatter {
            self.formatter = formatter
            reload = true
        }
        if reload { tableView.reloadData() }
        syncSelection(highlighted)
        setPassive(passive)
    }

    /// Row index of an extension in display order.
    func row(of ext: UInt16?) -> Int? {
        ext.flatMap { rowOfExt[$0] }
    }

    private func applySort() {
        rows = ExtensionSorting.sorted(snapshot.rows, by: sort) { [kinds] in kinds.kind($0) }
        rowOfExt = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.ext, $0.offset) })
    }

    /// Mirrors the highlight into the table's selection.
    private func syncSelection(_ highlighted: UInt16?) {
        let want = row(of: highlighted)
        let have = tableView.selectedRow >= 0 ? tableView.selectedRow : nil
        guard want != have else { return }
        syncing = true
        if let want {
            tableView.selectRowIndexes(IndexSet(integer: want), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        syncing = false
    }

    /// Moves the passive marker and scrolls its row into view when it changes (P1-54).
    private func setPassive(_ ext: UInt16?) {
        let old = passive
        passive = ext
        for r in [row(of: old), row(of: ext)].compactMap({ $0 }) {
            (tableView.rowView(atRow: r, makeIfNecessary: false) as? ExtensionRowView)?.isPassive = rows[r].ext == ext
        }
        if ext != old, let r = row(of: ext) { tableView.scrollRowToVisible(r) }
    }

    // MARK: Clicks and keys

    @objc private func rowClicked(_ sender: Any?) {
        handleClick(row: tableView.clickedRow)
    }

    /// A click on a row toggles its highlight; a click on empty space clears it.
    func handleClick(row r: Int) {
        if r >= 0 && r < rows.count {
            selection.toggleHighlight(rows[r].ext, origin: .extensionList)
        } else {
            selection.setHighlight(nil, origin: .extensionList)
        }
        syncSelection(selection.highlightedExtension)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing else { return }
        // Mouse clicks are handled by the click action (which knows about the toggle); only
        // keyboard moves (arrows, type-select) are taken from the selection here.
        if let type = NSApp.currentEvent?.type,
           [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .otherMouseDown].contains(type) {
            return
        }
        let r = tableView.selectedRow
        selection.setHighlight(r >= 0 && r < rows.count ? rows[r].ext : nil, origin: .extensionList)
    }

    // MARK: Sorting

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first, let key = d.key, let col = ExtensionColumn(rawValue: key) else { return }
        setSort(ExtensionSort(column: col, ascending: d.ascending))
    }

    /// Re-sorts, keeping the highlighted row selected and in view.
    func setSort(_ s: ExtensionSort) {
        guard s != sort else { return }
        sort = s
        applySort()
        tableView.reloadData()
        syncSelection(selection.highlightedExtension)
        if let r = row(of: selection.highlightedExtension) ?? row(of: passive) { tableView.scrollRowToVisible(r) }
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("ExtRow")
        let v = (tableView.makeView(withIdentifier: id, owner: nil) as? ExtensionRowView) ?? {
            let v = ExtensionRowView()
            v.identifier = id
            return v
        }()
        v.isPassive = row < rows.count && rows[row].ext == passive
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let col = ExtensionColumn(rawValue: tableColumn.identifier.rawValue), row < rows.count else {
            return nil
        }
        let item = rows[row]
        if col == .color {
            let id = NSUserInterfaceItemIdentifier("ExtSwatch")
            let v = (tableView.makeView(withIdentifier: id, owner: nil) as? ExtensionSwatchCell) ?? {
                let v = ExtensionSwatchCell()
                v.identifier = id
                return v
            }()
            v.swatch.color = item.color
            return v
        }
        let id = NSUserInterfaceItemIdentifier("ExtText." + col.rawValue)
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? ExtensionTextCell) ?? {
            let c = ExtensionTextCell(numeric: col == .bytes || col == .percent || col == .files)
            c.identifier = id
            return c
        }()
        let text = self.text(col, item)
        cell.label.stringValue = text
        switch col {
        case .name:
            cell.label.textColor = item.ext == ExtensionTable.none ? .secondaryLabelColor : .labelColor
            cell.label.font = .systemFont(ofSize: Self.fontSize, weight: .medium)
            cell.label.toolTip = nil
        case .kind:
            cell.label.textColor = .secondaryLabelColor
            cell.label.toolTip = text.isEmpty ? nil : text
        case .bytes:
            cell.label.textColor = .labelColor
            cell.label.toolTip = Self.byteCountTip(item.bytes, formatter)
        case .percent, .files:
            cell.label.textColor = .secondaryLabelColor
            cell.label.toolTip = nil
        case .color:
            break
        }
        return cell
    }

    /// The text a cell shows (also used for accessibility and tests).
    func text(_ col: ExtensionColumn, _ item: ExtensionRow) -> String {
        switch col {
        case .color: ""
        case .name: item.displayName
        case .kind: kinds.kind(item)
        case .bytes: formatter.string(item.bytes)
        case .percent: ExtensionText.percent(snapshot.fraction(item), decimalSeparator: formatter.decimalSeparator)
        case .files: formatter.count(Int(clamping: item.files))
        }
    }

    static func byteCountTip(_ bytes: UInt64, _ f: SizeFormatter) -> String {
        bytes == 1 ? "1 byte" : f.count(Int(clamping: bytes)) + " bytes"
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard row < rows.count, tableColumn?.identifier.rawValue == ExtensionColumn.name.rawValue else { return nil }
        return rows[row].name
    }
}

// MARK: Views

/// A row with the passive marker (P1-54): a soft tint and a short accent bar at the leading
/// edge, distinct from the selection (which is the highlight).
final class ExtensionRowView: NSTableRowView {
    var isPassive = false {
        didSet { if isPassive != oldValue { needsDisplay = true } }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isPassive, !isSelected else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
        bounds.fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isPassive else { return }
        let bar = NSRect(x: 2, y: 4, width: 3, height: bounds.height - 8)
        let color: NSColor = isSelected && isEmphasized ? .alternateSelectedControlTextColor : .controlAccentColor
        color.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// Keeps the columns fitted to the pane: Description absorbs width changes, so the numbers
/// stay visible at any pane width (down to the columns' minimums).
final class ExtensionScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let table = documentView as? NSTableView else { return }
        let width = contentView.bounds.width
        if abs(table.frame.width - width) > 0.5 { table.sizeToFit() }
    }
}

final class ExtensionSwatchCell: NSTableCellView {
    let swatch = ExtensionSwatchView()

    init() {
        super.init(frame: .zero)
        swatch.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swatch)
        NSLayoutConstraint.activate([
            swatch.centerXAnchor.constraint(equalTo: centerXAnchor, constant: 1),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: ExtensionSwatchView.side + 2),
            swatch.heightAnchor.constraint(equalToConstant: ExtensionSwatchView.side + 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

final class ExtensionTextCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(numeric: Bool) {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.alignment = numeric ? .right : .left
        label.font = numeric
            ? .monospacedDigitSystemFont(ofSize: ExtensionTableController.fontSize, weight: .regular)
            : .systemFont(ofSize: ExtensionTableController.fontSize)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}
