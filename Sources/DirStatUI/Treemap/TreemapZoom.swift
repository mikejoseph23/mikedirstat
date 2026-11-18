import DirStatCore
import Foundation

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
