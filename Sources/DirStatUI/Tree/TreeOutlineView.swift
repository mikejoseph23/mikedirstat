import AppKit
import DirStatCore

/// The tree's columns. Name is the outline column and stays first; the others can be
/// reordered, resized and hidden, and all of that persists (autosave plus the hidden set).
enum TreeColumn: String, CaseIterable {
    case name, size, percent, items, modified

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("TreeColumn." + rawValue) }

    init?(_ id: NSUserInterfaceItemIdentifier?) {
        guard let raw = id?.rawValue, raw.hasPrefix("TreeColumn.") else { return nil }
        self.init(rawValue: String(raw.dropFirst("TreeColumn.".count)))
    }

    var title: String {
        switch self {
        case .name: return String(localized: "Name", bundle: .l10n, comment: "Tree column title (noun).")
        case .size: return String(localized: "Size", bundle: .l10n, comment: "Tree column title (noun).")
        case .percent: return String(localized: "% of Parent", bundle: .l10n,
                                     comment: "Tree column title: share of the enclosing folder's size, in percent.")
        case .items: return String(localized: "Items", bundle: .l10n,
                                   comment: "Tree column title: number of files and folders inside a folder.")
        case .modified: return String(localized: "Modified", bundle: .l10n,
                                      comment: "Tree column title: date the item was last modified.")
        }
    }

    var width: CGFloat {
        switch self {
        case .name: return 280
        case .size: return 92
        case .percent: return 120
        case .items: return 88
        case .modified: return 180
        }
    }

    var minWidth: CGFloat {
        switch self {
        case .name: return 140
        case .size: return 64
        case .percent: return 70
        case .items: return 44
        case .modified: return 80
        }
    }

    /// The sort a header click selects first. % of Parent sorts by size.
    var sortKey: ChildSortKey {
        switch self {
        case .name: return .name
        case .size, .percent: return .size
        case .items: return .itemCount
        case .modified: return .modified
        }
    }

    /// Names start A to Z; sizes, counts and dates start largest or newest first.
    var defaultAscending: Bool { self == .name }

    var headerAlignment: NSTextAlignment {
        switch self {
        case .size, .items: return .right
        default: return .left
        }
    }

    var canHide: Bool { self != .name }

    /// The column whose header shows the indicator for a sort.
    static func column(for key: ChildSortKey) -> TreeColumn {
        switch key {
        case .name: return .name
        case .size: return .size
        case .itemCount: return .items
        case .modified: return .modified
        }
    }

    static func sort(from descriptor: NSSortDescriptor) -> ChildSort? {
        guard let key = descriptor.key, let col = TreeColumn(rawValue: key) else { return nil }
        return ChildSort(col.sortKey, ascending: descriptor.ascending)
    }

    func descriptor(ascending: Bool) -> NSSortDescriptor {
        NSSortDescriptor(key: rawValue, ascending: ascending)
    }

    static let autosaveName = "MDSTreeOutline"
    static let hiddenDefaultsKey = "MDSTreeHiddenColumns"
}

/// `NSOutlineView` with a capped recursive expand: Option-click on a disclosure triangle and
/// Option-Right expand at most `recursiveDepthCap` levels and `recursiveFolderCap` folders,
/// breadth first, so Option on the root of a 5 million item scan stays instant (P1-13).
final class TreeOutlineView: NSOutlineView {
    static let recursiveDepthCap = 5
    static let recursiveFolderCap = 400

    override func expandItem(_ item: Any?, expandChildren: Bool) {
        guard expandChildren else {
            super.expandItem(item, expandChildren: false)
            return
        }
        expandRecursively(item)
    }

    /// Breadth-first expand of `item` and its descendants, within the caps.
    func expandRecursively(_ item: Any?) {
        var budget = TreeOutlineView.recursiveFolderCap
        var level: [Any] = item.map { [$0] } ?? []
        var depth = 0
        while !level.isEmpty && depth <= TreeOutlineView.recursiveDepthCap && budget > 0 {
            var next: [Any] = []
            for it in level where budget > 0 {
                guard isExpandable(it) else { continue }
                if !isItemExpanded(it) { super.expandItem(it, expandChildren: false) }
                budget -= 1
                guard depth < TreeOutlineView.recursiveDepthCap else { continue }
                for k in 0 ..< numberOfChildren(ofItem: it) {
                    if let c = child(k, ofItem: it), isExpandable(c) { next.append(c) }
                }
            }
            level = next
            depth += 1
        }
    }

    /// Bounded accessibility children for huge expanded folders (`AccessibleRows`).
    override func accessibilityChildren() -> [Any]? {
        AccessibleRows.children(of: self, all: super.accessibilityChildren())
    }

    // Marked deprecated only so that calling the deprecated super raises no warning.
    @available(macOS, deprecated: 10.10)
    override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        let value = super.accessibilityAttributeValue(attribute)
        guard attribute == .children else { return value }
        let box = UncheckedAccessibilityValue(value: value)
        return MainActor.assumeIsolated { UncheckedAccessibilityValue(value: AccessibleRows.children(of: self, all: box.value as? [Any])) }.value
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.option), selectedRow >= 0, let item = item(atRow: selectedRow) {
            switch event.keyCode {
            case 124: // Right arrow
                expandRecursively(item)
                return
            case 123: // Left arrow
                collapseItem(item, collapseChildren: true)
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}
