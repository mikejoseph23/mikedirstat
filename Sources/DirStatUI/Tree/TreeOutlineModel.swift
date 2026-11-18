import AppKit
import DirStatCore

/// One outline row's item. Created lazily, only for nodes whose parent has been expanded (or
/// for the scan root), and cached by node ID, so item identity is stable for the life of a
/// tree: selection and expansion carry over from scanning through finalize into loaded with
/// no reload (P1-01).
@MainActor
final class TreeItem: NSObject {
    let id: NodeID
    /// The children in display order. Nil until the item is first expanded: children are
    /// sorted and wrapped on first expand only.
    var childOrder: [NodeID]?
    /// The store revision `childOrder` was built at.
    var orderRevision: UInt64 = 0
    /// What the row showed last time it was configured (changed-rows-only refresh, P1-02).
    var shown: RowSignature?
    /// The row's content as last computed, valid for `shown` and `contentVersion`.
    var content: TreeRowContent?
    var contentVersion = -1

    init(id: NodeID) {
        self.id = id
    }

    override var description: String { "TreeItem(\(id))" }
}

/// The values a row's text depends on. A row is reconfigured only when this changes.
struct RowSignature: Equatable {
    var size: UInt64
    var logical: UInt64
    var parentSize: UInt64
    var items: UInt32
    var flags: UInt16
    var childCount: UInt32
    var spinner: Bool
    var expandable: Bool
}

/// How a folder's displayed children differ from the store's current order.
enum OrderChange: Equatable {
    case unchanged
    /// Same children, new order.
    case reordered([NodeID])
    /// Children were added or removed (tombstones, Undo).
    case membership([NodeID])
}

/// The outline's data, independent of the view: lazily created item wrappers over a
/// `FileTree`, each folder's displayed child order, and the sort. Tested without AppKit views.
@MainActor
final class TreeOutlineModel {
    private(set) var tree: FileTree?
    private(set) var sort: ChildSort = .sizeDescending
    private var items: [NodeID: TreeItem] = [:]

    /// Folders with more children than this are re-sorted only at finalize, not live (P1-04).
    static let liveResortChildLimit = 50_000

    init() {}

    /// Starts over for a new tree (new scan or rescan): every wrapper is dropped.
    func reset(tree: FileTree?, sort: ChildSort) {
        self.tree = tree
        self.sort = sort
        items.removeAll(keepingCapacity: false)
    }

    /// Number of wrappers created so far.
    var wrapperCount: Int { items.count }

    /// The wrapper for `id`, if one exists.
    func existingItem(_ id: NodeID) -> TreeItem? { items[id] }

    /// The wrapper for `id`, created on first use.
    func item(_ id: NodeID) -> TreeItem {
        if let it = items[id] { return it }
        let it = TreeItem(id: id)
        items[id] = it
        return it
    }

    var rootItem: TreeItem? { tree == nil ? nil : item(0) }

    /// True when the row gets a disclosure triangle: a visible folder that is listed (a pending
    /// folder has no disclosure contents, P1-03) and has visible children. Cloud-only folders,
    /// mount points and inaccessible folders are never listed with children, so they are never
    /// expandable (P1-39, P1-46).
    func isExpandable(_ id: NodeID) -> Bool {
        guard let tree, Int(id) < tree.count else { return false }
        let f = tree.nodeFlags(id)
        guard f.contains(.directory), f.contains(.listed), !f.contains(.tombstone) else { return false }
        if f.contains(.mountPoint) || f.contains(.dataless) || f.contains(.inaccessible) { return false }
        return tree.visibleChildCount(id) > 0
    }

    /// The displayed children of `item`, sorted on first request.
    func children(of item: TreeItem) -> [NodeID] {
        if let order = item.childOrder { return order }
        let order = currentOrder(of: item.id)
        item.childOrder = order
        item.orderRevision = tree?.revision ?? 0
        return order
    }

    func childCount(of item: TreeItem) -> Int {
        isExpandable(item.id) ? children(of: item).count : 0
    }

    func child(at index: Int, of item: TreeItem) -> TreeItem {
        self.item(children(of: item)[index])
    }

    /// The store's current visible children of `id` in the current sort (tombstones skipped,
    /// P2-04). While scanning, a live sort is re-sorted if the cached view is stale.
    func currentOrder(of id: NodeID) -> [NodeID] {
        guard let tree else { return [] }
        if tree.isSortedViewStale(of: id, by: sort) {
            return tree.refreshSortedChildren(of: id, by: sort)
        }
        let order = tree.sortedChildren(of: id, by: sort)
        // A cached view built before a child vanished mid-scan still lists it (P2-04).
        if tree.tombstoneCount > 0 && order.contains(where: { tree.isTombstoned($0) }) {
            return tree.refreshSortedChildren(of: id, by: sort)
        }
        return order
    }

    /// Compares what `item` shows with the store. `liveOnly`: skip folders above the live
    /// re-sort limit (they still report membership changes).
    func orderChange(for item: TreeItem, liveOnly: Bool) -> OrderChange {
        guard let tree, let shown = item.childOrder else { return .unchanged }
        let blockStable = !hasMembershipChange(item, shown: shown, tree: tree)
        if blockStable {
            if item.orderRevision == tree.revision { return .unchanged }
            if liveOnly && shown.count > TreeOutlineModel.liveResortChildLimit { return .unchanged }
            if liveOnly && !sort.isLive { return .unchanged }
        }
        let now = currentOrder(of: item.id)
        if blockStable && now == shown {
            item.orderRevision = tree.revision
            return .unchanged
        }
        return blockStable ? .reordered(now) : .membership(now)
    }

    /// Records that `item` now shows `order`.
    func apply(_ order: [NodeID], to item: TreeItem) {
        item.childOrder = order
        item.orderRevision = tree?.revision ?? 0
    }

    private func hasMembershipChange(_ item: TreeItem, shown: [NodeID], tree: FileTree) -> Bool {
        if tree.tombstoneCount == 0 { return shown.count != Int(tree.childCount[Int(item.id)]) }
        if shown.count != tree.visibleChildCount(item.id) { return true }
        for id in shown where tree.isTombstoned(id) { return true }
        return false
    }

    /// Changes the sort. Every folder's order is dropped and rebuilt on demand (from the
    /// store's cached sorted views).
    func setSort(_ sort: ChildSort) {
        guard sort != self.sort else { return }
        self.sort = sort
        for it in items.values { it.childOrder = nil }
    }

    /// Forgets a collapsed folder's order so the next expand sorts afresh while scanning.
    func dropOrderIfStale(_ item: TreeItem) {
        guard let tree, item.childOrder != nil, item.orderRevision != tree.revision else { return }
        item.childOrder = nil
    }

    /// The row signature for `id` now.
    func signature(_ id: NodeID, isScanning: Bool) -> RowSignature? {
        guard let tree, Int(id) < tree.count else { return nil }
        let i = Int(id)
        let p = tree.parent[i]
        let f = tree.nodeFlags(id)
        let state = tree.directoryState(id)
        let spinner = isScanning && (state == .pending || (state == .listed && tree.pendingDescendants(id) > 0))
        return RowSignature(size: tree.allocatedSize(id), logical: tree.logicalSize[i],
                            parentSize: p == FileTree.noParent ? 0 : tree.size[Int(p)],
                            items: tree.itemCount[i], flags: f.rawValue, childCount: tree.childCount[i],
                            spinner: spinner, expandable: isExpandable(id))
    }
}

/// When the live re-sort may run (P1-04): on a 1 second tick while scanning, paused while the
/// mouse is down, a menu is open, or the tree was scrolled in the last second.
struct ResortPolicy {
    static let interval: TimeInterval = 1
    static let scrollQuietPeriod: TimeInterval = 1

    static func isPaused(mouseDown: Bool, menuOpen: Bool, lastUserScroll: TimeInterval?, now: TimeInterval) -> Bool {
        if mouseDown || menuOpen { return true }
        if let s = lastUserScroll, now - s < scrollQuietPeriod { return true }
        return false
    }

    static func isDue(lastResort: TimeInterval?, now: TimeInterval) -> Bool {
        guard let last = lastResort else { return true }
        return now - last >= interval
    }
}

/// The remembered expanded folders of a rescan, by path (P2-13). Resolved on each refresh tick
/// as nodes appear; whatever is still unresolved at finalize is dropped.
struct PendingExpansion {
    /// Paths still waiting, sorted so a parent comes before its children.
    private(set) var paths: [String]

    init(_ paths: [String] = []) {
        self.paths = paths.sorted()
    }

    var isEmpty: Bool { paths.isEmpty }

    /// The folders that can be expanded now, parents first: the node exists, is listed and
    /// expandable, and its parent is expanded (or is resolved earlier in the same pass). They
    /// are removed from the set. A path whose node is gone or not expandable once listed is
    /// dropped too.
    mutating func resolve(in tree: FileTree, isExpandable: (NodeID) -> Bool,
                          isExpanded: (NodeID) -> Bool) -> [NodeID] {
        var ready: [NodeID] = []
        var scheduled = Set<NodeID>()
        var keep: [String] = []
        for path in paths {
            guard let id = tree.node(atPath: path) else {
                keep.append(path)
                continue
            }
            if tree.directoryState(id) == .pending && !tree.nodeFlags(id).contains(.incomplete) {
                keep.append(path)
                continue
            }
            guard isExpandable(id) else { continue }   // listed but empty or a leaf: drop
            if isExpanded(id) { continue }             // already open: done
            let p = tree.parent[Int(id)]
            if id == 0 || isExpanded(p) || scheduled.contains(p) {
                ready.append(id)
                scheduled.insert(id)
            } else {
                keep.append(path)
            }
        }
        paths = keep
        return ready
    }

    /// Finalize: anything unresolved is dropped.
    mutating func dropAll() {
        paths.removeAll()
    }
}
