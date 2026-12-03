import AppKit
import DirStatCore

/// The tree and treemap context menus. A right-click first selects what is under the cursor
/// (single selection, P1-27), then the menu offers the same actions as the menu bar, enabled
/// from the same `FileActions.availability(_:)`, with the reason as a tooltip when disabled.
@MainActor
final class FileActionMenu: NSObject, NSMenuDelegate {
    enum Place {
        case tree
        case treemap
    }

    let app: AppState
    let place: Place
    /// Selects the clicked item; returns false when the click hit nothing (no menu then).
    var prepare: () -> Bool = { true }

    init(app: AppState, place: Place) {
        self.app = app
        self.place = place
    }

    /// The menu, retaining this delegate.
    func makeMenu() -> NSMenu {
        let menu = RetainingMenu(title: place == .tree
            ? String(localized: "Tree", bundle: .l10n, comment: "Title of the tree's context menu (the folder tree pane).")
            : String(localized: "Treemap", bundle: .l10n, comment: "Title of the treemap's context menu."))
        menu.owner = self
        menu.delegate = self
        menu.autoenablesItems = false
        return menu
    }

    /// The entries, in order (nil is a separator).
    func entries() -> [(FileAction, String)?] {
        let a = app.actions
        var out: [(FileAction, String)?] = [
            (.revealInFinder, String(localized: "Reveal in Finder", bundle: .l10n, comment: "Context menu item.")),
            (.quickLook, a.quickLookTitle),
            (.copyPath, String(localized: "Copy Path", bundle: .l10n,
                               comment: "Context menu item: copies the item's file path to the clipboard.")),
            nil,
        ]
        switch place {
        case .tree:
            out.append((.zoomToFolder, String(localized: "Zoom Treemap to Folder", bundle: .l10n,
                                              comment: "Tree context menu item: zooms the treemap to the selected folder.")))
        case .treemap:
            out.append((.zoomIn, String(localized: "Zoom In", bundle: .l10n, comment: "Treemap context menu item.")))
            out.append((.zoomOut, String(localized: "Zoom Out", bundle: .l10n, comment: "Treemap context menu item.")))
            out.append((.resetZoom, String(localized: "Reset Zoom", bundle: .l10n,
                                           comment: "Treemap context menu item: shows the whole scan again.")))
        }
        out.append(nil)
        out.append((.moveToTrash, String(localized: "Move to Trash", bundle: .l10n, comment: "Context menu item.")))
        return out
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard prepare() else { return }
        let a = app.actions
        for entry in entries() {
            guard let (action, title) = entry else {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            let availability = a.availability(action)
            item.isEnabled = availability.isEnabled
            item.toolTip = availability.reason
            menu.addItem(item)
        }
    }

    @objc func run(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = FileAction(rawValue: raw) else { return }
        app.actions.perform(action)
    }

    // MARK: Factories

    /// The tree's menu: a right-click selects the clicked row first (nothing on empty space).
    static func forTree(app: AppState, outline: NSOutlineView) -> NSMenu {
        let m = FileActionMenu(app: app, place: .tree)
        m.prepare = { [weak outline] in
            guard let outline else { return false }
            let row = outline.clickedRow
            guard row >= 0 else {
                // A mouse click on empty space: no menu. A menu opened from the keyboard or by
                // accessibility (no clicked row) acts on the selection.
                return !FileActionMenu.isMouseEvent(NSApp.currentEvent) && outline.selectedRow >= 0
            }
            if outline.selectedRow != row {
                // The delegate writes the selection to SelectionModel (origin .tree).
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            return true
        }
        return m.makeMenu()
    }

    static func isMouseEvent(_ event: NSEvent?) -> Bool {
        guard let t = event?.type else { return false }
        return [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp].contains(t)
    }

    /// The treemap's menu; the view selects the tile under the cursor before asking for it.
    static func forTreemap(app: AppState) -> NSMenu {
        FileActionMenu(app: app, place: .treemap).makeMenu()
    }
}

/// An `NSMenu` that keeps its (weak) delegate alive.
final class RetainingMenu: NSMenu {
    var owner: AnyObject?
}
