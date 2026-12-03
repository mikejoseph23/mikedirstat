import SwiftUI

/// The actions in the menu bar, with Finder's wording and shortcuts:
///
/// - File: Reveal in Finder (Command-R), Quick Look “name” (Command-Y; Space in the panes),
///   Move to Trash (Command-Delete).
/// - Edit: Undo and Redo of Move to Trash (Command-Z, Shift-Command-Z), from any pane;
///   Copy Path (Option-Command-C).
/// - View: Zoom In (Command-Plus, also Command-=), Zoom Out (Command-Minus), Reset Zoom
///   (Command-0), Select Enclosing Folder (Command-Up Arrow, as in Finder).
///
/// Each item is enabled from `FileActions.availability(_:)`, the same source as the context
/// menus and the toolbar; a disabled item's tooltip says why.
public struct ActionCommands: Commands {
    let app: AppState

    public init(app: AppState) {
        self.app = app
    }

    public var body: some Commands {
        let actions = app.actions
        CommandGroup(after: .newItem) {
            Divider()
            ActionMenuButton(actions: actions, action: .revealInFinder, title: ActionTitle.revealInFinder)
                .keyboardShortcut("r", modifiers: .command)
            ActionMenuButton(actions: actions, action: .quickLook, title: actions.quickLookTitle)
                .keyboardShortcut("y", modifiers: .command)
            Divider()
            ActionMenuButton(actions: actions, action: .moveToTrash, title: ActionTitle.moveToTrash)
                .keyboardShortcut(.delete, modifiers: .command)
        }
        CommandGroup(replacing: .undoRedo) {
            ActionMenuButton(actions: actions, action: .undo, title: actions.undoTitle)
                .keyboardShortcut("z", modifiers: .command)
            ActionMenuButton(actions: actions, action: .redo, title: actions.redoTitle)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            ActionMenuButton(actions: actions, action: .copyPath, title: ActionTitle.copyPath)
                .keyboardShortcut("c", modifiers: [.command, .option])
        }
        CommandGroup(after: .toolbar) {
            ActionMenuButton(actions: actions, action: .zoomIn, title: ActionTitle.zoomIn)
                .keyboardShortcut("+", modifiers: .command)
            ActionMenuButton(actions: actions, action: .zoomOut, title: ActionTitle.zoomOut)
                .keyboardShortcut("-", modifiers: .command)
            ActionMenuButton(actions: actions, action: .resetZoom, title: ActionTitle.resetZoom)
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            // Finder's Enclosing Folder (Command-Up Arrow), for the selection.
            Button("Select Enclosing Folder") { app.selectEnclosingFolder() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!app.canSelectEnclosingFolder)
        }
    }
}

/// Action names shared by the menu bar and the toolbar (Finder's wording).
enum ActionTitle {
    static let revealInFinder = String(localized: "Reveal in Finder", bundle: .l10n,
                                       comment: "File action: menu item and toolbar button.")
    static let moveToTrash = String(localized: "Move to Trash", bundle: .l10n,
                                    comment: "File action: menu item and toolbar button.")
    static let copyPath = String(localized: "Copy Path", bundle: .l10n,
                                 comment: "File action: copies the selected item's path. Menu item and toolbar button.")
    static let zoomIn = String(localized: "Zoom In", bundle: .l10n,
                               comment: "Treemap action: menu item and toolbar button.")
    static let zoomOut = String(localized: "Zoom Out", bundle: .l10n,
                                comment: "Treemap action: menu item and toolbar button.")
    static let resetZoom = String(localized: "Reset Zoom", bundle: .l10n,
                                  comment: "Treemap action: menu item that shows the whole scan again.")
    static let quickLook = String(localized: "Quick Look", bundle: .l10n,
                                  comment: "Toolbar button that previews the selected item (macOS feature name).")
}

/// One menu bar item bound to an action.
struct ActionMenuButton: View {
    let actions: FileActions
    let action: FileAction
    let title: String

    var body: some View {
        let availability = actions.availability(action)
        Button(title) { actions.perform(action) }
            .disabled(!availability.isEnabled)
            .help(availability.reason ?? "")
    }
}
