import AppKit
import DirStatCore
import Foundation

/// The file actions, one value per command. The menu bar, both context menus and the toolbar
/// all go through `FileActions.availability(_:)` and `FileActions.perform(_:)`.
public enum FileAction: String, CaseIterable, Sendable {
    case revealInFinder
    case quickLook
    case copyPath
    case moveToTrash
    case undo
    case redo
    case zoomIn
    case zoomOut
    case resetZoom
    /// The tree context menu's "Zoom Treemap to Folder" (the clicked folder, or a file's folder).
    case zoomToFolder
}

/// Whether an action can run now, and why not (shown as a tooltip on disabled items).
public struct ActionAvailability: Equatable, Sendable {
    public var isEnabled: Bool
    public var reason: String?

    public static let enabled = ActionAvailability(isEnabled: true, reason: nil)
    public static func disabled(_ reason: String?) -> ActionAvailability {
        ActionAvailability(isEnabled: false, reason: reason)
    }
}

/// Facts about the scanned volume that the rules need, gathered once per tree.
public struct VolumeFacts: Sendable, Equatable {
    /// The mount point of the scanned root's volume, when known.
    public var mountPoint: String?
    /// The user's home folder, for `~/.Trash`.
    public var home: String

    public init(mountPoint: String?, home: String = NSHomeDirectory()) {
        self.mountPoint = mountPoint
        self.home = home
    }
}

/// Pure rules behind the actions (P1-24, P1-29, P1-47), independent of any view.
public enum ActionRules {
    // MARK: Reasons (tooltips)

    public static let notLoadedReason = "Available when the scan finishes."
    public static let busyReason = "Wait for the current Trash operation to finish."
    public static let noSelectionReason = "Select an item first."
    public static let volumeGoneReason = "The volume is not available."
    public static let rootReason = "The scanned folder itself can’t be moved to the Trash. Rescan or choose another folder."
    public static let inaccessibleReason = "MikeDirStat couldn’t read this folder, so it won’t move it to the Trash."
    public static let mountPointReason = "This is another volume. Eject it in Finder instead."
    public static let datalessFileReason = "This file is only in iCloud. Moving it to the Trash frees no space on this Mac and deletes it from your other devices."
    public static let cloudFolderReason = "This folder is only in iCloud. Moving it to the Trash frees no space on this Mac and deletes it from your other devices."
    public static let inTrashReason = "This item is already in the Trash."
    public static let readOnlyReason = "This volume is read-only."
    public static let quickLookDatalessReason = "This item is only in iCloud. Quick Look would download it."

    /// Why Move to Trash is refused for `id` by the node rules alone (no scan state, no disk
    /// access), or nil when the node may be trashed. Read-only volumes are checked separately
    /// (`isReadOnly`), because that needs `statfs`.
    ///
    /// Refused: the scan root, inaccessible nodes, mount points, dataless files and cloud-only
    /// folders, anything in a Trash folder. Allowed: symlinks (the link only), packages, folders
    /// that merely contain cloud-only or inaccessible items, folders marked incomplete.
    public static func trashRefusal(_ id: NodeID, in tree: FileTree, facts: VolumeFacts) -> String? {
        guard Int(id) < tree.count, tree.isVisible(id) else { return noSelectionReason }
        if id == 0 { return rootReason }
        let f = tree.nodeFlags(id)
        if f.contains(.mountPoint) { return mountPointReason }
        if f.contains(.inaccessible) { return inaccessibleReason }
        if f.contains(.dataless) { return f.contains(.directory) ? cloudFolderReason : datalessFileReason }
        if isInTrashFolder(tree.path(of: id), home: facts.home) { return inTrashReason }
        return nil
    }

    /// Quick Look is refused for cloud-only items: it would download them (P1-47).
    public static func quickLookRefusal(_ id: NodeID, in tree: FileTree) -> String? {
        guard Int(id) < tree.count, tree.isVisible(id) else { return noSelectionReason }
        return tree.nodeFlags(id).contains(.dataless) ? quickLookDatalessReason : nil
    }

    /// True for `~/.Trash`, any `.Trashes` folder (`/.Trashes`, `/Volumes/X/.Trashes`) and
    /// anything inside them. A `.Trash` folder anywhere counts too (other users' Trash when
    /// scanning `/Users`).
    public static func isInTrashFolder(_ path: String, home: String) -> Bool {
        let trash = (home as NSString).appendingPathComponent(".Trash")
        if path == trash || path.hasPrefix(trash + "/") { return true }
        for comp in path.split(separator: "/", omittingEmptySubsequences: true) where comp == ".Trashes" || comp == ".Trash" {
            return true
        }
        return false
    }

    /// True when the file system holding `path` is mounted read-only. Unknown counts as writable
    /// (the trash call then reports the real error).
    public static func isReadOnly(_ path: String) -> Bool {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return false }
        return fs.f_flags & UInt32(MNT_RDONLY) != 0
    }

    // MARK: Key repeat (P1-26)

    /// A held-down Command-Delete sends auto-repeat key events; each trash needs its own press.
    public static func isKeyRepeat(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return event.isARepeat
    }

    // MARK: Selection after a trash (P1-20, P1-17)

    /// The node to select after `id` is trashed: the next sibling in the tree's sort order,
    /// else the previous one, else the parent (Finder moves to the next item the same way).
    /// Computed before the detach, while `id` is still in its parent's order.
    public static func neighbor(afterTrashing id: NodeID, in tree: FileTree, sort: ChildSort) -> NodeID? {
        guard Int(id) < tree.count, id != 0 else { return nil }
        let parent = tree.parent[Int(id)]
        guard parent != FileTree.noParent else { return nil }
        let siblings = tree.sortedChildren(of: parent, by: sort).filter { !tree.isTombstoned($0) }
        if let i = siblings.firstIndex(of: id) {
            if i + 1 < siblings.count { return siblings[i + 1] }
            if i > 0 { return siblings[i - 1] }
        }
        return parent
    }

    // MARK: Missing items (P1-49)

    /// The full paths from the scan root down to `id`, root first.
    public static func chainPaths(to id: NodeID, in tree: FileTree) -> [(id: NodeID, path: String)] {
        guard let chain = tree.path(from: 0, to: id) else { return [] }
        return chain.map { ($0, tree.path(of: $0)) }
    }

    /// Index of the topmost path in `paths` (root first) that no longer exists, or nil when all
    /// exist. Uses `lstat` (a symlink is checked as a link, never followed).
    public static func topmostMissing(_ paths: [String], exists: (String) -> Bool = ActionRules.exists) -> Int? {
        for (k, p) in paths.enumerated() where !exists(p) { return k }
        return nil
    }

    public static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// True when the volume at `mountPoint` is mounted (the startup volume always is).
    public static func isVolumeMounted(_ mountPoint: String?) -> Bool {
        guard let mp = mountPoint, mp != "/" else { return true }
        return VolumeInfo.mountPoint(of: mp) == mp
    }
}

/// What trashing a subtree frees, for the "In Trash this session" chip and the notes (P1-28,
/// P2-10, P2-15). Collected before the detach and finished from its effect.
public struct TrashAccounting: Sendable, Equatable {
    /// Bytes of files flagged as clones in the subtree (they may share blocks with copies).
    public var cloneBytes: UInt64 = 0
    /// Hard link groups touched by the subtree.
    public var hardLinkGroups: Set<Int> = []

    public init() {}

    /// Walks the visible part of `root`'s subtree.
    public static func collect(_ root: NodeID, in tree: FileTree) -> TrashAccounting {
        var a = TrashAccounting()
        var stack: [NodeID] = [root]
        while let n = stack.popLast() {
            let f = tree.nodeFlags(n)
            if f.contains(.directory) {
                for c in tree.children(n) where !tree.isTombstoned(NodeID(c)) { stack.append(NodeID(c)) }
                continue
            }
            if f.contains(.hardLink), let g = tree.hardLinks.group(of: n) {
                a.hardLinkGroups.insert(g)
            } else if f.contains(.clone) {
                a.cloneBytes &+= tree.size[Int(n)]
            }
        }
        return a
    }

    /// Bytes the chip may count after the detach: what left the totals, minus clones (shared
    /// blocks) and hard-linked inodes with links outside the scan (their space stays in use).
    /// Groups that still have visible links moved their bytes to a surviving link, so the
    /// detach's root delta already excludes them.
    public func reclaimable(rootDelta: Int64, in tree: FileTree) -> UInt64 {
        var freed = rootDelta < 0 ? UInt64(-rootDelta) : 0
        var held: UInt64 = cloneBytes
        for g in hardLinkGroups {
            let group = tree.hardLinks.groups[g]
            let visible = group.links.contains { tree.isVisible($0) }
            if !visible && group.hasUnseenLinks { held &+= group.allocated }
        }
        freed = freed > held ? freed - held : 0
        return freed
    }
}

/// The wording of every note the actions show. Kept in one place so the tests can check it.
public enum ActionWording {
    public static let noTrashOnVolume = "This volume has no Trash. Delete the item in Finder."
    public static let hardLinkRemains = "No space freed: other links to this file remain."
    public static let hardLinkOutside = "Other links to this file exist outside the scanned folder; emptying the Trash will not free its space."
    public static let cloneNote = "May free less space than shown: this file shares blocks with copies."
    public static let volumeNotAvailable = "The volume is not available."

    public static func quoted(_ name: String) -> String { "“\(name)”" }

    public static func undoActionName(_ name: String) -> String { "Move to Trash of \(quoted(name))" }

    public static func movedToTrash(_ name: String) -> String { "Moved \(quoted(name)) to the Trash." }

    public static func gone(_ name: String) -> String {
        "\(quoted(name)) is no longer on disk. It was removed from the list."
    }

    public static func goneDuringScan(_ name: String) -> String {
        "\(quoted(name)) is no longer on disk."
    }

    public static let rootGone = "The scanned folder is no longer there. Rescan or choose another folder."

    public static func kindChanged(_ name: String, nowFolder: Bool) -> String {
        "\(quoted(name)) was not moved to the Trash: it is now a \(nowFolder ? "folder" : "file"). Rescan to update the list."
    }

    public static func trashFailed(_ name: String, _ error: String) -> String {
        "\(quoted(name)) could not be moved to the Trash. \(error)"
    }

    public static func putBack(_ name: String) -> String { "Put \(quoted(name)) back." }

    public static func undoOccupied(_ name: String, folder: String) -> String {
        "Couldn’t put \(quoted(name)) back: an item with that name is already in \(quoted(folder)). It is still in the Trash."
    }

    public static func undoParentGone(_ name: String, folder: String) -> String {
        "Couldn’t put \(quoted(name)) back: its folder \(quoted(folder)) is gone. It is still in the Trash."
    }

    public static func undoVolumeGone(_ name: String) -> String {
        "Couldn’t put \(quoted(name)) back: the volume is not available. It is still in that volume’s Trash."
    }

    public static func undoNotInTrash(_ name: String) -> String {
        "Couldn’t put \(quoted(name)) back: it is no longer in the Trash."
    }

    public static func undoFailed(_ name: String, _ error: String) -> String {
        "Couldn’t put \(quoted(name)) back: \(error) It is still in the Trash."
    }

    public static func chip(_ bytes: String) -> String { "In Trash this session: \(bytes)" }
    public static let chipHelp = "Moving items to the Trash frees no space until the Trash is emptied. Items that free nothing (hard links with other links, files that share blocks with copies) are not counted. If the scanned folder contains the Trash, its row updates only after a Rescan."
}
