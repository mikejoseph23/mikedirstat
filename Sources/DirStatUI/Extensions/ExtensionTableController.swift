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

    /// Where the sort persists across launches (nil in tests).
    private let defaults: UserDefaults?

    static let autosaveName = "MDSExtensionTable"

    init(selection: SelectionModel, defaults: UserDefaults? = nil) {
        self.selection = selection
        self.defaults = defaults
        tableView = ExtensionTableView()
        scrollView = ExtensionScrollView()
        super.init()
        if let raw = defaults?.string(forKey: ExtensionSort.defaultsKey), let s = ExtensionSort(encoded: raw) {
            sort = s
        }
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
        if defaults != nil {
            // Column widths persist across launches (the sort persists through `defaults`).
            t.autosaveName = Self.autosaveName
            t.autosaveTableColumns = true
        }
        t.sortDescriptors = [Self.descriptor(sort)]
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.action = #selector(rowClicked(_:))
        t.setAccessibilityLabel(String(localized: "File types", bundle: .l10n,
                                       comment: "VoiceOver label of the extension list table."))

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
            col.headerToolTip = String(localized: "Color in the treemap", bundle: .l10n,
                                       comment: "Header tooltip of the extension list's color swatch column.")
        case .name:
            col.width = 92; col.minWidth = 48; col.maxWidth = 240
            col.resizingMask = .userResizingMask
        case .kind:
            col.width = 140; col.minWidth = 40; col.maxWidth = 10_000
            col.resizingMask = [.autoresizingMask, .userResizingMask]
            col.headerToolTip = String(localized: "The kind of file, as macOS describes it", bundle: .l10n,
                                       comment: "Header tooltip of the extension list's Description column.")
        case .bytes:
            col.width = 70; col.minWidth = 60; col.maxWidth = 140
            col.resizingMask = .userResizingMask
        case .percent:
            col.width = 60; col.minWidth = 48; col.maxWidth = 120
            col.resizingMask = .userResizingMask
            col.headerToolTip = String(localized: "Share of everything scanned", bundle: .l10n,
                                       comment: "Header tooltip of the extension list's % of Total column.")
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
        defaults?.set(s.encoded, forKey: ExtensionSort.defaultsKey)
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
            v.setAccessibilityElement(false)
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
        TreeStyle.setSpoken(cell.label, Self.spoken(col, text: text, item))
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

    /// What VoiceOver reads for a cell: counts and shares get their unit.
    static func spoken(_ col: ExtensionColumn, text: String, _ item: ExtensionRow) -> String {
        switch col {
        case .percent:
            return String(localized: "\(text) of the total", bundle: .l10n,
                          comment: "VoiceOver text of a % of Total cell. %@ is a percentage, such as 12.3%.")
        case .files:
            return String(localized: "\(Int(clamping: item.files)) files", bundle: .l10n,
                          comment: "VoiceOver text of a Files cell in the extension list. %lld is the number of files.")
        default: return text
        }
    }

    static func byteCountTip(_ bytes: UInt64, _ f: SizeFormatter) -> String {
        TreeRowFormat.byteCount(bytes)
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
        let high = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor.controlAccentColor.withAlphaComponent(high ? 0.24 : 0.10).setFill()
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
        addSubview(swatch)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Frame layout, no constraints: the first layout of a large table stays cheap.
    override func layout() {
        super.layout()
        let side = ExtensionSwatchView.side + 2
        swatch.frame = NSRect(x: floor((bounds.width - side) / 2) + 1, y: floor((bounds.height - side) / 2),
                              width: side, height: side)
    }
}

final class ExtensionTextCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(numeric: Bool) {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.alignment = numeric ? .right : .left
        label.font = numeric
            ? .monospacedDigitSystemFont(ofSize: ExtensionTableController.fontSize, weight: .regular)
            : .systemFont(ofSize: ExtensionTableController.fontSize)
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Frame layout, no constraints (see ExtensionSwatchCell).
    override func layout() {
        super.layout()
        let font = label.font ?? .systemFont(ofSize: ExtensionTableController.fontSize)
        let h = ceil(font.ascender - font.descender + font.leading) + 1
        label.frame = NSRect(x: 1, y: floor((bounds.height - h) / 2), width: max(0, bounds.width - 2), height: h)
    }
}
