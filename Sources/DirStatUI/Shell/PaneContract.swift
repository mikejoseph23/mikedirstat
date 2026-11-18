// The contract between the shell (Milestone 7) and the three panes (Milestones 8, 10, 11).
//
// Each pane is one public SwiftUI view with a no-argument initializer, in its own folder:
//
//     Tree/TreePane.swift              TreePane()         Milestone 8
//     Treemap/TreemapPane.swift        TreemapPane()      Milestone 10
//     Extensions/ExtensionsPane.swift  ExtensionsPane()   Milestone 11
//
// A pane may add files in its own folder freely. It must not edit shell files (`Shell/`,
// `AppState.swift`); if it needs a shell change, it says so in its summary.
//
// Reading state: `@Environment(AppState.self) private var app`.
//
//   app.state            ScanState: .idle, .scanning, .finalizing, .loaded(.complete | .partial(reason)), .failed
//   app.tree             FileTree?, non-nil while scanning, finalizing and loaded. Node IDs never change
//                        for the life of a tree; a new scan gives a new tree (compare with ===).
//   app.result           ScanResult?, set at loaded.
//   app.refreshTick      UInt64, bumps about 4 times a second while scanning and once per state change.
//                        Live views refresh their visible rows when it changes (never per batch).
//   app.formatter        SizeFormatter, the only way to print a size. Follows the units preference live.
//   app.selection        SelectionModel (see below).
//   app.canMutate        Bool, loaded and the volume connected (Trash, Undo).
//   app.canZoom          Bool, loaded.
//   app.restore          RescanRestore?, after a rescan: expandedPaths and sort for the tree pane.
//                        (The shell restores the selection itself, as soon as the node appears, and the
//                        zoom root at finalize.)
//   app.treeMemory       TreePaneMemory, the tree pane keeps `expanded` and `sort` current so a rescan
//                        can carry them over.
//   app.scanGeneration   Int, bumps when a new scan or rescan starts (clear per-scan state on change).
//   app.quickLook        weak QuickLookControlling?, Milestone 13 installs it for Escape routing.
//
// When each pane is shown (owned by the shell, P1-06):
//
//   scanning, finalizing: TreePane (live), the shell's "available when the scan finishes" placeholder in
//                         place of ExtensionsPane, the shell's ScanProgressView in place of TreemapPane.
//   loaded:               all three panes.
//   idle, failed:         no panes (start screen).
//
// SelectionModel (main actor, @Observable), the only writer of selection, highlight and zoom:
//
//   selected: NodeID?                 select(_:origin:)            any pane; widens the zoom (P1-14)
//   highlightedExtension: UInt16?     setHighlight(_:origin:)      extension list only (and Escape)
//                                     toggleHighlight(_:origin:)   a second click on the row clears it
//   passiveExtension: UInt16?         derived from `selected`; extension list marker only (P1-54)
//   zoomRoot: NodeID (0 = scan root)  zoom(to:origin:), zoomOut(origin:), resetZoom(origin:)
//                                     treemap and Milestone 13 commands; check app.canZoom first
//   lastChange: SelectionChange       (kind, origin, serial): ignore changes whose origin is your own
//
// Origins: .tree, .treemap, .extensionList, .command, .action, .restore, .shell.
// Writing the current value again is a no-op and produces no change.
