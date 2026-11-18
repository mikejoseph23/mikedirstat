import DirStatCore
import Foundation
import Observation

/// Who made a selection, highlight or zoom change. Panes compare `SelectionModel.lastChange`
/// with their own origin to avoid echoing their own writes back (P1-27).
public enum ChangeOrigin: Sendable, Equatable {
    case tree
    case treemap
    case extensionList
    /// Menu commands and shortcuts (zoom in, out, reset).
    case command
    /// File actions (selection moving to a neighbor after a trash, Undo).
    case action
    /// The shell restoring state after a rescan (P1-50).
    case restore
    /// The shell itself (new scan, Escape).
    case shell
}

/// One change to `SelectionModel`.
public struct SelectionChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case selection
        case highlight
        case zoom
        /// Everything was reset (new scan or rescan).
        case reset
    }

    public let kind: Kind
    public let origin: ChangeOrigin
    /// Increases by one with every change, so observers can tell two equal changes apart.
    public let serial: UInt64
}

/// The single source of truth for selection, extension highlight and treemap zoom. All three
/// panes read and write these only through this model.
///
/// - One selected node (single selection only in v1, P1-27).
/// - The extension highlight is set only by the user clicking a row in the extension list.
///   The selected file's extension is a separate, derived, passive marker that never lights
///   up the treemap (P1-54).
/// - Zoom rule (P1-14, P2-11): a selection outside the zoom root widens the zoom to the nearest
///   common ancestor of the zoom root and the selection; selecting an ancestor of the zoom
///   root widens to that ancestor. The highlight and the passive marker never change the zoom.
///   No zoom lock, no zoom history.
@MainActor
@Observable
public final class SelectionModel {
    /// The tree the IDs refer to. Set by `AppState` when a scan starts.
    public private(set) var tree: FileTree?
    /// The selected node, or nil.
    public private(set) var selected: NodeID?
    /// The extension the user highlighted in the extension list (an extension ID), or nil.
    public private(set) var highlightedExtension: UInt16?
    /// The treemap's zoom root (a folder). The scan root (0) when not zoomed.
    public private(set) var zoomRoot: NodeID = 0
    /// The most recent change, for feedback-loop avoidance.
    public private(set) var lastChange = SelectionChange(kind: .reset, origin: .shell, serial: 0)

    public init() {}

    /// The selected file's extension ID: the passive marker for the extension list (P1-54).
    /// Nil for folders, symlinks, special files and no selection. Never sets the highlight.
    public var passiveExtension: UInt16? {
        guard let tree, let id = selected, Int(id) < tree.count else { return nil }
        let f = tree.nodeFlags(id)
        if f.contains(.directory) || f.contains(.symlink) || f.contains(.special) { return nil }
        return tree.ext[Int(id)]
    }

    /// True when the treemap is zoomed below the scan root.
    public var isZoomed: Bool { zoomRoot != 0 }

    // MARK: Writes

    /// Selects a node (or clears the selection with nil). A selection outside the zoom root
    /// widens the zoom (P1-14). Selecting the current selection again is a no-op.
    public func select(_ id: NodeID?, origin: ChangeOrigin) {
        guard id != selected else { return }
        selected = id
        if let id, let tree {
            let widened = SelectionModel.widenedZoom(zoomRoot: zoomRoot, selection: id, in: tree)
            if widened != zoomRoot { zoomRoot = widened }
        }
        bump(.selection, origin)
    }

    /// Sets or clears the extension highlight. Only the extension list (and the shell's Escape
    /// routing) should call this. Never changes the zoom or the selection.
    public func setHighlight(_ ext: UInt16?, origin: ChangeOrigin) {
        guard ext != highlightedExtension else { return }
        highlightedExtension = ext
        bump(.highlight, origin)
    }

    /// Clicking the highlighted row again clears it (P2-14).
    public func toggleHighlight(_ ext: UInt16, origin: ChangeOrigin) {
        setHighlight(highlightedExtension == ext ? nil : ext, origin: origin)
    }

    /// Sets the zoom root (a folder). The caller checks that zoom is allowed (loaded, a
    /// non-empty folder; P1-19). The selection is left as it is.
    public func zoom(to folder: NodeID, origin: ChangeOrigin) {
        guard folder != zoomRoot else { return }
        if let tree, Int(folder) < tree.count, !tree.isDirectory(folder) { return }
        zoomRoot = folder
        bump(.zoom, origin)
    }

    /// Zooms out one level (to the zoom root's parent). No-op at the scan root.
    public func zoomOut(origin: ChangeOrigin) {
        guard let tree, zoomRoot != 0 else { return }
        zoom(to: tree.parent[Int(zoomRoot)], origin: origin)
    }

    /// Back to the scan root.
    public func resetZoom(origin: ChangeOrigin) {
        zoom(to: 0, origin: origin)
    }

    /// Clears everything for a new tree (new scan or rescan): no selection, no highlight,
    /// zoom at the root.
    public func reset(tree: FileTree?) {
        self.tree = tree
        selected = nil
        highlightedExtension = nil
        zoomRoot = 0
        bump(.reset, .shell)
    }

    private func bump(_ kind: SelectionChange.Kind, _ origin: ChangeOrigin) {
        lastChange = SelectionChange(kind: kind, origin: origin, serial: lastChange.serial &+ 1)
    }

    // MARK: Zoom rule

    /// The zoom root after selecting `selection` (P1-14): unchanged if the selection is inside
    /// the zoom root's subtree, otherwise the nearest common ancestor of the two (which is the
    /// selection itself when it is an ancestor of the zoom root).
    public nonisolated static func widenedZoom(zoomRoot: NodeID, selection: NodeID, in tree: FileTree) -> NodeID {
        if zoomRoot == 0 || selection == zoomRoot { return zoomRoot }
        let n = tree.count
        guard Int(selection) < n, Int(zoomRoot) < n else { return 0 }
        // Ancestors of the zoom root, itself included.
        var zoomChain = Set<NodeID>()
        var cur = zoomRoot
        while true {
            zoomChain.insert(cur)
            let p = tree.parent[Int(cur)]
            if p == FileTree.noParent { break }
            cur = p
        }
        // Walk up from the selection to the first node on that chain.
        cur = selection
        while true {
            // The zoom root itself (selection inside: unchanged) or one of its ancestors
            // (the nearest common ancestor).
            if zoomChain.contains(cur) { return cur }
            let p = tree.parent[Int(cur)]
            if p == FileTree.noParent { return 0 }
            cur = p
        }
    }

    /// True when `id` is `ancestor` or below it.
    public nonisolated static func isInSubtree(_ id: NodeID, of ancestor: NodeID, in tree: FileTree) -> Bool {
        var cur = id
        while true {
            if cur == ancestor { return true }
            let p = tree.parent[Int(cur)]
            if p == FileTree.noParent { return false }
            cur = p
        }
    }
}
