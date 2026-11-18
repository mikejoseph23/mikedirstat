import DirStatCore
import Foundation

/// What a rescan carries over, by path (P1-50): the selection, the expanded folders, the sort
/// order and the zoom root. The old tree is gone by the time these are used, so nothing here
/// holds a node ID.
///
/// The shell restores the selection (on each tick, as soon as its node appears) and the zoom
/// root (at finalize, falling back to the deepest ancestor that still exists). The tree pane
/// restores `expandedPaths` and `sort` itself, from `AppState.restore`, resolving the pending
/// set on each refresh tick and dropping what is still unresolved at finalize (P2-13).
public struct RescanRestore: Sendable, Equatable {
    public var selectedPath: String?
    public var expandedPaths: [String]
    public var sort: ChildSort?
    public var zoomRootPath: String?

    public init(selectedPath: String? = nil, expandedPaths: [String] = [], sort: ChildSort? = nil,
                zoomRootPath: String? = nil) {
        self.selectedPath = selectedPath
        self.expandedPaths = expandedPaths
        self.sort = sort
        self.zoomRootPath = zoomRootPath
    }

    /// The deepest node on `path` that exists in `tree` (the root at worst), for the zoom
    /// fallback. Nil when `path` is not under the tree's root.
    public static func deepestExisting(_ path: String, in tree: FileTree) -> NodeID? {
        if let id = tree.node(atPath: path) { return id }
        var p = path
        let root = tree.rootPath
        while p.count > root.count {
            p = (p as NSString).deletingLastPathComponent
            if let id = tree.node(atPath: p) { return id }
        }
        return p == root || path.hasPrefix(root) ? 0 : nil
    }
}

/// Pane state the shell remembers across a rescan but does not own. The tree pane keeps it
/// current (expand, collapse, sort); the shell turns it into a `RescanRestore`.
@MainActor
public final class TreePaneMemory {
    /// Expanded folders (node IDs of the current tree).
    public var expanded: Set<NodeID> = []
    /// The tree's current sort.
    public var sort: ChildSort = .sizeDescending

    public init() {}
}
