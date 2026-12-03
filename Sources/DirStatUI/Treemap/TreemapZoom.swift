import DirStatCore
import Foundation
import QuartzCore

/// Treemap zoom rules (P1-13, P1-19, P2-11), independent of any view.
public enum TreemapZoomRules {
    /// A folder can become the zoom root when it is visible (not trashed) and has bytes.
    /// Files and zero-byte folders cannot; packages and folders of partial results can.
    public static func isZoomable(_ id: NodeID, in tree: FileTree) -> Bool {
        guard Int(id) < tree.count, tree.isDirectory(id), tree.isVisible(id) else { return false }
        return tree.size[Int(id)] > 0
    }

    /// Double-click drill-in: the direct child folder of `zoomRoot` that contains `clicked`
    /// (the tile's node). Nil when the tile is a file sitting directly in the zoom root, the
    /// zoom root itself (its remainder), outside the zoom root, or a zero-byte folder.
    public static func drillTarget(zoomRoot: NodeID, clicked: NodeID, in tree: FileTree) -> NodeID? {
        guard Int(clicked) < tree.count, clicked != zoomRoot else { return nil }
        var cur = clicked
        while true {
            let p = tree.parent[Int(cur)]
            if p == FileTree.noParent { return nil }
            if p == zoomRoot { break }
            cur = p
        }
        return isZoomable(cur, in: tree) ? cur : nil
    }

    /// Zoom In (Milestone 13, Command-Plus): the selected folder, or the selected file's
    /// parent folder. Nil when that is not zoomable or already the zoom root.
    public static func zoomInTarget(selection: NodeID?, zoomRoot: NodeID, in tree: FileTree) -> NodeID? {
        guard let s = selection, Int(s) < tree.count else { return nil }
        var target = s
        if !tree.isDirectory(s) {
            let p = tree.parent[Int(s)]
            if p == FileTree.noParent { return nil }
            target = p
        }
        guard target != zoomRoot, isZoomable(target, in: tree) else { return nil }
        return target
    }

    /// The breadcrumb path: the scan root through the zoom root, in order.
    public static func breadcrumb(zoomRoot: NodeID, in tree: FileTree) -> [NodeID] {
        guard Int(zoomRoot) < tree.count else { return [0] }
        var chain: [NodeID] = []
        var cur = zoomRoot
        while true {
            chain.append(cur)
            let p = tree.parent[Int(cur)]
            if p == FileTree.noParent { break }
            cur = p
        }
        return chain.reversed()
    }
}

/// Zoom commands, with the availability rules applied. Milestone 13 binds its View menu
/// items (Zoom In, Zoom Out, Reset Zoom) and the tree's "Zoom Treemap to Folder" to these.
/// Zoom is unavailable during a scan and while finalizing (`canZoom` is loaded only, P1-19).
@MainActor
extension AppState {
    /// True when `folder` may become the zoom root now.
    public func canZoomTreemap(to folder: NodeID) -> Bool {
        guard canZoom, let tree, folder != selection.zoomRoot else { return false }
        return TreemapZoomRules.isZoomable(folder, in: tree)
    }

    /// Zooms the treemap to `folder` (a visible folder with bytes). Returns false when refused.
    @discardableResult
    public func zoomTreemap(to folder: NodeID, origin: ChangeOrigin) -> Bool {
        guard canZoomTreemap(to: folder) else { return false }
        selection.zoom(to: folder, origin: origin)
        return true
    }

    /// The folder Zoom In would go to: the selected folder, or the selected file's parent.
    public var treemapZoomInTarget: NodeID? {
        guard canZoom, let tree else { return nil }
        return TreemapZoomRules.zoomInTarget(selection: selection.selected, zoomRoot: selection.zoomRoot, in: tree)
    }

    public var canZoomTreemapIn: Bool { treemapZoomInTarget != nil }

    /// Zoom In: to the selected folder, or the selected file's parent (P1-13).
    @discardableResult
    public func zoomTreemapIn(origin: ChangeOrigin) -> Bool {
        guard let target = treemapZoomInTarget else { return false }
        return zoomTreemap(to: target, origin: origin)
    }

    public var canZoomTreemapOut: Bool { canZoom && selection.zoomRoot != 0 }

    /// Zoom Out: one level up. Always allowed above the scan root once loaded, even from a
    /// zoom root that was emptied by a trash (P1-17).
    @discardableResult
    public func zoomTreemapOut(origin: ChangeOrigin) -> Bool {
        guard canZoomTreemapOut else { return false }
        selection.zoomOut(origin: origin)
        return true
    }

    public var canResetTreemapZoom: Bool { canZoomTreemapOut }

    /// Reset Zoom: back to the scan root.
    @discardableResult
    public func resetTreemapZoom(origin: ChangeOrigin) -> Bool {
        guard canResetTreemapZoom else { return false }
        selection.resetZoom(origin: origin)
        return true
    }

    /// Select Enclosing Folder (Command-Up Arrow): the selection's parent, while a tree is
    /// shown. Never above the scan root.
    public var canSelectEnclosingFolder: Bool {
        guard showsPanes, let tree, let s = selection.selected, Int(s) < tree.count, tree.isVisible(s) else { return false }
        return tree.parent[Int(s)] != FileTree.noParent
    }

    public func selectEnclosingFolder() {
        guard canSelectEnclosingFolder, let tree, let s = selection.selected else { return }
        selection.select(tree.parent[Int(s)], origin: .command)
    }

    /// Breadcrumb click: zoom out to an ancestor of the zoom root (or stay). Allowed whenever
    /// loaded; ancestors are always folders.
    @discardableResult
    public func zoomTreemapOut(toAncestor folder: NodeID, origin: ChangeOrigin) -> Bool {
        guard canZoom, let tree, folder != selection.zoomRoot,
              SelectionModel.isInSubtree(selection.zoomRoot, of: folder, in: tree) else { return false }
        selection.zoom(to: folder, origin: origin)
        return true
    }
}

/// The geometry of the zoom transition (P1-19), independent of any view.
enum TreemapZoomTransition {
    enum Direction: Equatable {
        /// The new root is inside the old one: grow out of its rectangle.
        case zoomIn
        /// The old root is inside the new one: shrink back into its rectangle.
        case zoomOut
        /// Neither (or the same root): crossfade.
        case unrelated
    }

    static func direction(from old: NodeID, to new: NodeID, in tree: FileTree) -> Direction {
        guard old != new, Int(old) < tree.count, Int(new) < tree.count else { return .unrelated }
        if SelectionModel.isInSubtree(new, of: old, in: tree) { return .zoomIn }
        if SelectionModel.isInSubtree(old, of: new, in: tree) { return .zoomOut }
        return .unrelated
    }

    /// The transform that maps a layer filling `bounds` (anchor point at its center) onto `rect`.
    static func transform(from bounds: CGRect, to rect: CGRect) -> CATransform3D {
        guard bounds.width > 0, bounds.height > 0 else { return CATransform3DIdentity }
        let sx = max(rect.width, 0.5) / bounds.width, sy = max(rect.height, 0.5) / bounds.height
        let scale = CATransform3DMakeScale(sx, sy, 1)
        return CATransform3DConcat(scale, CATransform3DMakeTranslation(rect.midX - bounds.midX, rect.midY - bounds.midY, 0))
    }
}

/// Keyboard navigation inside the focused treemap, over what the treemap draws (visible items
/// with bytes, inside the zoom root), in size order like the layout.
enum TreemapKeyboard {
    enum Move: Equatable {
        /// Up: the enclosing folder, never above the zoom root.
        case parent
        /// Down: the largest item inside the selected folder.
        case firstChild
        /// Left and Right: the next smaller or next larger sibling.
        case nextSibling
        case previousSibling
    }

    /// The node a move selects, or nil when there is nowhere to go. With nothing selected (or
    /// the selection outside the zoom root) any move selects the zoom root's largest item.
    static func target(_ move: Move, selected: NodeID?, zoomRoot: NodeID, in tree: FileTree) -> NodeID? {
        guard let order = tree.sizeOrder, Int(zoomRoot) < tree.count else { return nil }
        func drawn(_ id: UInt32) -> Bool { tree.isVisible(id) && tree.size[Int(id)] > 0 }
        func largestChild(_ dir: NodeID) -> NodeID? {
            guard tree.isDirectory(dir) else { return nil }
            return order.sortedChildren(of: dir, in: tree).first(where: drawn)
        }
        guard let s = selected, Int(s) < tree.count, tree.isVisible(s),
              SelectionModel.isInSubtree(s, of: zoomRoot, in: tree) else {
            return largestChild(zoomRoot)
        }
        switch move {
        case .parent:
            guard s != zoomRoot else { return nil }
            let p = tree.parent[Int(s)]
            return p == FileTree.noParent ? nil : p
        case .firstChild:
            return largestChild(s)
        case .nextSibling, .previousSibling:
            guard s != zoomRoot else { return largestChild(s) }
            let p = tree.parent[Int(s)]
            guard p != FileTree.noParent else { return nil }
            let siblings = order.sortedChildren(of: p, in: tree).filter(drawn)
            guard let i = siblings.firstIndex(of: s) else { return siblings.first }
            let j = move == .nextSibling ? i + 1 : i - 1
            return siblings.indices.contains(j) ? siblings[j] : nil
        }
    }
}

/// What VoiceOver reads for the treemap: what it shows and what is selected.
enum TreemapAccessibility {
    static let label = String(localized: "Treemap", bundle: .l10n, comment: "VoiceOver label of the treemap view.")
    static let help = String(localized: "Click a tile to select it and double-click to zoom in. With the treemap focused, the arrow keys move the selection and Return zooms in.",
                             bundle: .l10n, comment: "VoiceOver help of the treemap view.")

    @MainActor
    static func value(selected: NodeID?, zoomRoot: NodeID, in tree: FileTree, rootName: String,
                      formatter: SizeFormatter) -> String {
        let showing = zoomRoot == 0 ? rootName : tree.name(zoomRoot)
        guard let id = selected, Int(id) < tree.count, tree.isVisible(id) else {
            return String(localized: "Showing \(showing). Nothing selected.", bundle: .l10n,
                          comment: "VoiceOver value of the treemap. %@ is the name of the folder it shows.")
        }
        // The selection's details are standalone phrases joined by a localized separator.
        var details = [id == 0 ? rootName : tree.name(id)]
        if tree.isDirectory(id) {
            details.append(String(localized: "folder", bundle: .l10n,
                                  comment: "VoiceOver, treemap selection details, after the item's name: the item is a folder."))
        }
        details.append(formatter.string(for: id, in: tree))
        let p = tree.parent[Int(id)]
        if p != FileTree.noParent {
            let share = TreeRowFormat.percentString(TreeRowFormat.percentOfParent(child: tree.size[Int(id)], parent: tree.size[Int(p)]))
            let parentName = p == 0 ? rootName : tree.name(p)
            details.append(String(localized: "\(share) of \(parentName)", bundle: .l10n,
                                  comment: "VoiceOver, treemap selection details: the item's share of its folder. The first %@ is a percentage such as 60.0%, the second the folder's name."))
        }
        if !SelectionModel.isInSubtree(id, of: zoomRoot, in: tree) {
            details.append(String(localized: "outside the zoomed folder", bundle: .l10n,
                                  comment: "VoiceOver, treemap selection details: the selected item is not inside the folder the treemap shows."))
        }
        let separator = String(localized: ", ", bundle: .l10n,
                               comment: "Separator between the phrases of a VoiceOver description (name, kind, size, share).")
        return String(localized: "Showing \(showing). Selected: \(details.joined(separator: separator)).", bundle: .l10n,
                      comment: "VoiceOver value of the treemap. The first %@ is the name of the folder it shows; the second is the selected item's name and details, separated by commas.")
    }
}
