import AppKit
import DirStatCore

/// What the SwiftUI side hands the outline on every update. Plain values, so SwiftUI calls
/// `updateNSView` whenever one of them changes.
struct TreeInputs: Equatable {
    var treeID: ObjectIdentifier?
    var tick: UInt64
    var state: ScanState
    var selectionSerial: UInt64
    var zoomRoot: NodeID
    var formatter: SizeFormatter
    var access: FullDiskAccessStatus
    var showsLogicalSize = true
}

/// The outline's data source and delegate: lazy items from `TreeOutlineModel`, live refresh
/// on the shell's tick, the paused live re-sort, selection sync with `SelectionModel`, and the
/// rescan restore of expanded folders.
@MainActor
final class TreeOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let app: AppState
    let model = TreeOutlineModel()
    let icons = TreeIconCache()
    private(set) weak var outline: TreeOutlineView?
    private weak var scrollView: NSScrollView?

    private var inputs: TreeInputs?
    private var context = TreeRowContext()
    private var contextVersion = 0

    // Re-sort pause state (P1-04).
    private var menuDepth = 0
    private var lastUserScroll: TimeInterval?
    private var lastResort: TimeInterval?
    /// Injectable for tests.
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var isMouseDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    /// The tree and the rescan restore, from `AppState` (injectable for tests).
    lazy var treeSource: () -> FileTree? = { [unowned self] in self.app.tree }
    lazy var restoreSource: () -> RescanRestore? = { [unowned self] in self.app.restore }

    // Per-tree state.
    private var pendingExpansion = PendingExpansion()
    private var rootExpanded = false
    private var finalResortDone = false
    private var appliedRevision: UInt64 = 0
    private var appliedTombstones = 0
    private var retryTimer: Timer?

    // Reentrancy guards.
    private var silentSelection = 0
    private var silentExpansion = 0
    private var programmaticScroll = 0
    private var observers: [NSObjectProtocol] = []

    init(app: AppState) {
        self.app = app
        super.init()
    }

    // MARK: Setup

    /// Builds the scroll view and outline view.
    func makeView() -> NSScrollView {
        let outline = TreeOutlineView()
        outline.headerView = NSTableHeaderView()
        outline.style = .fullWidth
        outline.usesAlternatingRowBackgroundColors = true
        outline.gridStyleMask = []
        outline.intercellSpacing = NSSize(width: 6, height: 0)
        outline.rowHeight = TreeStyle.rowHeight
        outline.rowSizeStyle = .custom
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.allowsColumnReordering = true
        outline.allowsColumnResizing = true
        outline.allowsColumnSelection = false
        outline.allowsTypeSelect = true
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.floatsGroupRows = false

        for col in TreeColumn.allCases {
            let c = NSTableColumn(identifier: col.identifier)
            c.title = col.title
            c.width = col.width
            c.minWidth = col.minWidth
            c.maxWidth = col == .name ? 4000 : 600
            c.headerCell.alignment = col.headerAlignment
            c.sortDescriptorPrototype = col.descriptor(ascending: col.defaultAscending)
            c.resizingMask = [.userResizingMask, .autoresizingMask]
            outline.addTableColumn(c)
            if col == .name { outline.outlineTableColumn = c }
        }
        let hidden = Set(UserDefaults.standard.stringArray(forKey: TreeColumn.hiddenDefaultsKey) ?? [])
        for c in outline.tableColumns {
            if let col = TreeColumn(c.identifier), col.canHide { c.isHidden = hidden.contains(col.rawValue) }
        }
        outline.autosaveName = TreeColumn.autosaveName
        outline.autosaveTableColumns = true
        outline.headerView?.menu = makeHeaderMenu()
        outline.menu = FileActionMenu.forTree(app: app, outline: outline)

        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.contentView.postsBoundsChangedNotifications = true

        self.outline = outline
        scrollView = scroll
        installObservers(scroll)
        syncSortDescriptors()
        return scroll
    }

    private func installObservers(_ scroll: NSScrollView) {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView,
                                        queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteScroll() }
        })
        observers.append(nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuDepth += 1 }
        })
        observers.append(nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.menuDepth = max(0, self.menuDepth - 1)
            }
        })
    }

    func tearDown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        retryTimer?.invalidate()
        retryTimer = nil
    }

    private func noteScroll() {
        if programmaticScroll == 0 { lastUserScroll = now() }
    }

    private func makeHeaderMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Columns", bundle: .l10n,
                                             comment: "Title of the tree header's menu that shows and hides columns."))
        for col in TreeColumn.allCases where col.canHide {
            let item = NSMenuItem(title: col.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = col.rawValue
            menu.addItem(item)
        }
        menu.delegate = self
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let col = TreeColumn(rawValue: raw),
              let c = outline?.tableColumn(withIdentifier: col.identifier) else { return }
        c.isHidden.toggle()
        var hidden = Set(UserDefaults.standard.stringArray(forKey: TreeColumn.hiddenDefaultsKey) ?? [])
        if c.isHidden { hidden.insert(raw) } else { hidden.remove(raw) }
        UserDefaults.standard.set(hidden.sorted(), forKey: TreeColumn.hiddenDefaultsKey)
    }

    // MARK: Updates from SwiftUI

    func update(_ new: TreeInputs) {
        let old = inputs
        inputs = new
        let ctx = TreeRowContext(formatter: new.formatter, isScanning: new.state.isScanning, zoomRoot: new.zoomRoot,
                                 fullDiskAccess: new.access, showsLogicalSize: new.showsLogicalSize)
        if treeSource() !== model.tree {
            resetTree()
        }
        guard model.tree != nil, outline != nil else { return }
        let contextChanged = old == nil || old?.formatter != new.formatter || old?.access != new.access
            || old?.showsLogicalSize != new.showsLogicalSize
            || old?.zoomRoot != new.zoomRoot || old?.state.isScanning != new.state.isScanning
        context = ctx
        if contextChanged { contextVersion += 1 }
        if old?.tick != new.tick || old?.state != new.state || old?.treeID != new.treeID || contextChanged {
            refresh(force: contextChanged)
        }
        if old?.selectionSerial != new.selectionSerial || old?.treeID != new.treeID {
            applyExternalSelection()
        }
    }

    private func resetTree() {
        retryTimer?.invalidate()
        retryTimer = nil
        let tree = treeSource()
        model.reset(tree: tree, sort: app.treeMemory.sort)
        icons.reset()
        pendingExpansion = PendingExpansion(restoreSource()?.expandedPaths ?? [])
        rootExpanded = false
        finalResortDone = false
        lastResort = nil
        lastUserScroll = nil
        appliedRevision = tree?.revision ?? 0
        appliedTombstones = tree?.tombstoneCount ?? 0
        syncSortDescriptors()
        silently { outline?.reloadData() }
        // A new tree takes the keyboard focus unless something else has it (arrow keys work
        // at once; Tab moves on to the extension list and the treemap).
        if tree != nil {
            DispatchQueue.main.async { [weak self] in
                guard let outline = self?.outline, let window = outline.window else { return }
                let r = window.firstResponder
                if r == nil || r === window || r === window.contentView { window.makeFirstResponder(outline) }
            }
        }
    }

    // MARK: Refresh (each shell tick)

    /// One refresh: expand the root once listed, resolve the rescan's pending expansions,
    /// apply membership changes, run the live re-sort when due and not paused, the final
    /// re-sort at loaded, and reconfigure changed visible rows.
    func refresh(force: Bool = false) {
        guard let tree = model.tree, outline != nil, let state = inputs?.state else { return }
        if !rootExpanded, let root = model.rootItem, model.isExpandable(0) {
            expand(root)
            rootExpanded = true
        }
        if !pendingExpansion.isEmpty { resolvePendingExpansion(tree) }

        let t = now()
        if state.isScanning || state.isFinalizing {
            let membership = tree.tombstoneCount != appliedTombstones
            let due = state.isScanning && ResortPolicy.isDue(lastResort: lastResort, now: t)
            let paused = isResortPaused(t)
            if membership || (due && !paused) {
                resort(liveOnly: true, allowReorder: due && !paused)
                if due && !paused { lastResort = t }
            }
        } else if state.isLoaded {
            if !finalResortDone {
                if isResortPaused(t) {
                    scheduleRetry()
                } else {
                    finalResort()
                }
            } else if tree.revision != appliedRevision || tree.tombstoneCount != appliedTombstones {
                // A mutation (Trash, Undo): applied at once.
                resort(liveOnly: false, allowReorder: true)
            }
        }
        refreshVisibleRows(force: force)
    }

    private func finalResort() {
        retryTimer?.invalidate()
        retryTimer = nil
        guard let tree = model.tree else { return }
        if !pendingExpansion.isEmpty { resolvePendingExpansion(tree) }
        pendingExpansion.dropAll()
        resort(liveOnly: false, allowReorder: true)
        finalResortDone = true
        // The root is open and its largest child visible once loaded, unless the user has
        // already scrolled or selected something.
        if let outline, lastUserScroll == nil, outline.selectedRow < 0, outline.numberOfRows > 0 {
            programmatic { outline.scrollRowToVisible(0) }
        }
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    func isResortPaused(_ t: TimeInterval) -> Bool {
        ResortPolicy.isPaused(mouseDown: isMouseDown(), menuOpen: menuDepth > 0, lastUserScroll: lastUserScroll, now: t)
    }

    private func resolvePendingExpansion(_ tree: FileTree) {
        guard let outline else { return }
        let ready = pendingExpansion.resolve(in: tree, isExpandable: { self.model.isExpandable($0) },
                                             isExpanded: { id in self.model.existingItem(id).map { outline.isItemExpanded($0) } ?? false })
        for id in ready {
            let item = model.item(id)
            if outline.row(forItem: item) >= 0 || id == 0 { expand(item) }
        }
    }

    /// Expands `item`, first reloading its row if the outline still has it as not
    /// expandable (a folder listed since the row was last configured).
    private func expand(_ item: TreeItem) {
        guard let outline, !outline.isItemExpanded(item) else { return }
        if !outline.isExpandable(item) && model.isExpandable(item.id) {
            outline.reloadItem(item, reloadChildren: false)
        }
        outline.expandItem(item)
    }

    /// Reconfigures rows whose signature changed (changed rows only, never a full reload).
    /// A row whose expandability changed (a pending folder got listed) is reloaded so it gains
    /// its disclosure triangle.
    func refreshVisibleRows(force: Bool = false) {
        guard let outline else { return }
        let scanning = context.isScanning
        var reload: [TreeItem] = []
        outline.enumerateAvailableRowViews { _, row in
            guard let item = outline.item(atRow: row) as? TreeItem,
                  let sig = self.model.signature(item.id, isScanning: scanning) else { return }
            if !force && sig == item.shown && item.contentVersion == self.contextVersion { return }
            let expandChanged = item.shown.map { $0.expandable != sig.expandable } ?? false
            self.configureRow(row, item: item)
            if expandChanged { reload.append(item) }
        }
        for item in reload { outline.reloadItem(item, reloadChildren: false) }
    }

    private func configureRow(_ row: Int, item: TreeItem) {
        guard let outline else { return }
        let c = content(for: item)
        for (k, column) in outline.tableColumns.enumerated() {
            guard let view = outline.view(atColumn: k, row: row, makeIfNecessary: false) else { continue }
            configure(view, column: TreeColumn(column.identifier), content: c, item: item)
        }
    }

    private func content(for item: TreeItem) -> TreeRowContent {
        let sig = model.signature(item.id, isScanning: context.isScanning)
        if let c = item.content, item.contentVersion == contextVersion, item.shown == sig { return c }
        let c = TreeRowFormat.content(for: item.id, in: model.tree!, context: context)
        item.content = c
        item.contentVersion = contextVersion
        item.shown = sig
        return c
    }

    // MARK: Re-sort and membership

    private struct Anchor {
        let item: TreeItem
        let offset: CGFloat
    }

    /// Applies the store's order to every expanded, on-screen folder (parents first).
    /// Membership changes (tombstones, Undo) always apply; reorders only when `allowReorder`.
    func resort(liveOnly: Bool, allowReorder: Bool) {
        guard let tree = model.tree, let outline else { return }
        let anchor = captureAnchor()
        var changed = false
        let expanded = app.treeMemory.expanded.sorted()   // a child's ID is greater than its parent's
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        for id in expanded {
            guard let item = model.existingItem(id) else { continue }
            guard outline.isItemExpanded(item), outline.row(forItem: item) >= 0 else {
                model.dropOrderIfStale(item)
                continue
            }
            switch model.orderChange(for: item, liveOnly: liveOnly) {
            case .unchanged:
                continue
            case .reordered(let order):
                guard allowReorder else { continue }
                applyReorder(order, to: item)
                changed = true
            case .membership(let order):
                applyReload(order, to: item)
                changed = true
            }
        }
        NSAnimationContext.endGrouping()
        if changed {
            restoreSelection()
            restoreAnchor(anchor)
        }
        if allowReorder { appliedRevision = tree.revision }
        appliedTombstones = tree.tombstoneCount
    }

    /// Few moves: `moveItem` keeps rows, selection and nested expansion. Many: reload the
    /// folder's children and re-expand what was open below it.
    private func applyReorder(_ order: [NodeID], to item: TreeItem) {
        guard let outline, let old = item.childOrder else { return }
        if let moves = TreeOutlineController.moves(from: old, to: order, limit: 200) {
            model.apply(order, to: item)
            silently {
                outline.beginUpdates()
                for m in moves { outline.moveItem(at: m.from, inParent: item, to: m.to, inParent: item) }
                outline.endUpdates()
            }
        } else {
            applyReload(order, to: item)
        }
    }

    private func applyReload(_ order: [NodeID], to item: TreeItem) {
        guard let outline else { return }
        let keep = app.treeMemory.expanded
        model.apply(order, to: item)
        silently { outline.reloadItem(item, reloadChildren: true) }
        app.treeMemory.expanded = keep
        restoreExpansion(under: item.id)
    }

    /// Re-expands folders below `ancestor` that were expanded before a reload.
    private func restoreExpansion(under ancestor: NodeID) {
        guard let tree = model.tree, let outline else { return }
        for id in app.treeMemory.expanded.sorted() where id != ancestor {
            guard Int(id) < tree.count, tree.isVisible(id),
                  SelectionModel.isInSubtree(id, of: ancestor, in: tree),
                  let item = model.existingItem(id), !outline.isItemExpanded(item) else { continue }
            let p = tree.parent[Int(id)]
            guard let parent = model.existingItem(p), outline.isItemExpanded(parent), outline.row(forItem: item) >= 0 else {
                continue
            }
            silently { outline.expandItem(item) }
        }
    }

    /// Sequential moves turning `old` into `new` (same elements), or nil if more than `limit`.
    static func moves(from old: [NodeID], to new: [NodeID], limit: Int) -> [(from: Int, to: Int)]? {
        guard old.count == new.count else { return nil }
        var cur = old
        var out: [(from: Int, to: Int)] = []
        for i in 0 ..< new.count where cur[i] != new[i] {
            guard let j = cur[(i + 1)...].firstIndex(of: new[i]) else { return nil }
            cur.remove(at: j)
            cur.insert(new[i], at: i)
            out.append((j, i))
            if out.count > limit { return nil }
        }
        return out
    }

    private func captureAnchor() -> Anchor? {
        guard let outline else { return nil }
        let row = outline.selectedRow
        guard row >= 0, let item = outline.item(atRow: row) as? TreeItem else { return nil }
        let rect = outline.rect(ofRow: row)
        let visible = outline.visibleRect
        guard rect.intersects(visible) else { return nil }
        return Anchor(item: item, offset: rect.minY - visible.minY)
    }

    /// Keeps the selected row at its screen position after a re-sort (P1-04).
    private func restoreAnchor(_ anchor: Anchor?) {
        guard let anchor, let outline, let clip = scrollView?.contentView else { return }
        let row = outline.row(forItem: anchor.item)
        guard row >= 0 else { return }
        let rect = outline.rect(ofRow: row)
        var b = clip.bounds
        b.origin.y = rect.minY - anchor.offset
        let target = clip.constrainBoundsRect(b).origin
        guard abs(target.y - clip.bounds.origin.y) > 0.5 else { return }
        programmatic {
            clip.scroll(to: target)
            scrollView?.reflectScrolledClipView(clip)
        }
    }

    /// Re-selects `SelectionModel.selected` after a reload, without echoing.
    private func restoreSelection() {
        guard let outline else { return }
        guard let id = app.selection.selected, let item = model.existingItem(id) else { return }
        let row = outline.row(forItem: item)
        if row >= 0 && outline.selectedRow != row {
            silently { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
    }

    // MARK: Selection

    /// A selection change from elsewhere (treemap, commands, restore): expand the ancestors,
    /// select the row and scroll it into view, without writing back.
    func applyExternalSelection() {
        let change = app.selection.lastChange
        guard change.origin != .tree else { return }
        reveal(app.selection.selected)
    }

    func reveal(_ id: NodeID?) {
        guard let outline, let tree = model.tree else { return }
        guard let id, Int(id) < tree.count, tree.isVisible(id), let chain = tree.path(from: 0, to: id) else {
            if outline.selectedRow >= 0 { silently { outline.deselectAll(nil) } }
            return
        }
        for a in chain.dropLast() {
            let item = model.item(a)
            guard model.isExpandable(a) else { return }
            expand(item)
        }
        let row = outline.row(forItem: model.item(id))
        guard row >= 0 else { return }
        if outline.selectedRow != row {
            silently { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
        programmatic { outline.scrollRowToVisible(row) }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard silentSelection == 0, let outline else { return }
        let row = outline.selectedRow
        let id = row >= 0 ? (outline.item(atRow: row) as? TreeItem)?.id : nil
        app.selection.select(id, origin: .tree)
    }

    // MARK: Expansion

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] as? TreeItem else { return }
        // While scanning, a folder re-expanded after the store changed is sorted afresh.
        if inputs?.state.isBusy == true { model.dropOrderIfStale(item) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] as? TreeItem else { return }
        if silentExpansion == 0 { app.treeMemory.expanded.insert(item.id) }
        verifyChildren(of: item)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard silentExpansion == 0, let item = notification.userInfo?["NSObject"] as? TreeItem else { return }
        app.treeMemory.expanded.remove(item.id)
    }

    /// Guards against the outline holding children from an earlier order (it may cache the
    /// children of a collapsed folder): if what it shows is not the model's order, reload.
    private func verifyChildren(of item: TreeItem) {
        guard let outline, let order = item.childOrder else { return }
        let n = outline.numberOfChildren(ofItem: item)
        var same = n == order.count
        if same {
            for k in 0 ..< n where (outline.child(k, ofItem: item) as? TreeItem)?.id != order[k] {
                same = false
                break
            }
        }
        if !same { applyReload(order, to: item) }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard let outline else { return }
        let row = outline.clickedRow
        guard row >= 0, let item = outline.item(atRow: row), outline.isExpandable(item) else { return }
        if outline.isItemExpanded(item) {
            outline.collapseItem(item)
        } else if NSEvent.modifierFlags.contains(.option) {
            outline.expandRecursively(item)
        } else {
            outline.expandItem(item)
        }
    }

    // MARK: Sorting

    private func syncSortDescriptors() {
        guard let outline else { return }
        let sort = model.tree == nil ? app.treeMemory.sort : model.sort
        let col = TreeColumn.column(for: sort.key)
        let current = outline.sortDescriptors.first.flatMap(TreeColumn.sort(from:))
        guard current != sort else { return }
        silently { outline.sortDescriptors = [col.descriptor(ascending: sort.ascending)] }
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard silentSelection == 0, let d = outlineView.sortDescriptors.first, let sort = TreeColumn.sort(from: d) else { return }
        applySort(sort)
    }

    /// Re-sorts every expanded folder from the store's cached sorted views, keeping expansion,
    /// selection and the selected row's screen position.
    func applySort(_ sort: ChildSort) {
        guard let outline, sort != model.sort else { return }
        app.treeMemory.sort = sort
        let anchor = captureAnchor()
        let keep = app.treeMemory.expanded
        model.setSort(sort)
        silently { outline.reloadData() }
        app.treeMemory.expanded = keep
        if let root = model.rootItem, keep.contains(0) || rootExpanded {
            silently { outline.expandItem(root) }
        }
        restoreExpansion(under: 0)
        restoreSelection()
        restoreAnchor(anchor)
        if let tree = model.tree { appliedRevision = tree.revision }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return model.tree == nil ? 0 : 1 }
        return model.childCount(of: unsafeDowncast(item as AnyObject, to: TreeItem.self))
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item else { return model.rootItem! }
        return model.child(at: index, of: unsafeDowncast(item as AnyObject, to: TreeItem.self))
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        // Every item this outline sees is a TreeItem (the data source makes them all).
        model.isExpandable(unsafeDowncast(item as AnyObject, to: TreeItem.self).id)
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? TreeItem, let tableColumn, let col = TreeColumn(tableColumn.identifier) else { return nil }
        let view: NSTableCellView
        switch col {
        case .name:
            view = outlineView.makeView(withIdentifier: TreeNameCell.identifier, owner: nil) as? TreeNameCell ?? TreeNameCell(frame: .zero)
        case .size:
            view = outlineView.makeView(withIdentifier: TreeSizeCell.identifier, owner: nil) as? TreeSizeCell ?? TreeSizeCell(frame: .zero)
        case .percent:
            view = outlineView.makeView(withIdentifier: TreePercentCell.identifier, owner: nil) as? TreePercentCell ?? TreePercentCell(frame: .zero)
        case .items:
            view = outlineView.makeView(withIdentifier: TreeTextCell.itemsIdentifier, owner: nil) as? TreeTextCell
                ?? TreeTextCell(identifier: TreeTextCell.itemsIdentifier, alignment: .right, font: TreeStyle.numberFont)
        case .modified:
            view = outlineView.makeView(withIdentifier: TreeTextCell.dateIdentifier, owner: nil) as? TreeTextCell
                ?? TreeTextCell(identifier: TreeTextCell.dateIdentifier, alignment: .left, font: TreeStyle.font)
        }
        configure(view, column: col, content: content(for: item), item: item)
        return view
    }

    private func configure(_ view: NSView, column: TreeColumn?, content c: TreeRowContent, item: TreeItem) {
        switch column {
        case .name:
            guard let tree = model.tree else { return }
            (view as? TreeNameCell)?.configure(c, image: icons.image(for: c.icon, id: item.id, tree: tree))
        case .size: (view as? TreeSizeCell)?.configure(c)
        case .percent: (view as? TreePercentCell)?.configure(c)
        case .items: (view as? TreeTextCell)?.configure(c.itemsText, spoken: c.itemsSpoken)
        case .modified: (view as? TreeTextCell)?.configure(c.modifiedText)
        case nil: break
        }
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard let item = item as? TreeItem, TreeColumn(tableColumn?.identifier) == .name || tableColumn == nil else { return nil }
        return model.tree?.name(item.id)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        columnIndex != 0 && newColumnIndex != 0
    }

    // MARK: Helpers

    private func silently(_ body: () -> Void) {
        silentSelection += 1
        silentExpansion += 1
        defer {
            silentSelection -= 1
            silentExpansion -= 1
        }
        body()
    }

    private func programmatic(_ body: () -> Void) {
        programmaticScroll += 1
        defer { programmaticScroll -= 1 }
        body()
    }
}

extension TreeOutlineController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let outline else { return }
        for item in menu.items {
            guard let raw = item.representedObject as? String, let col = TreeColumn(rawValue: raw),
                  let c = outline.tableColumn(withIdentifier: col.identifier) else { continue }
            item.state = c.isHidden ? .off : .on
        }
    }
}
