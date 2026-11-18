import AppKit

/// Keyboard focus between the three panes (tree, extension list, treemap): Tab moves to the
/// next pane and Shift-Tab to the previous one, wrapping around. Only taken when the focus is
/// already in a pane (or nowhere), so Tab still moves between controls elsewhere (the New Scan
/// overlay, sheets, Full Keyboard Access in the toolbar).
@MainActor
enum PaneFocus {
    static let tabKeyCode: UInt16 = 48

    /// The focusable view of each pane on screen, in Tab order.
    static func panes(in window: NSWindow) -> [NSView] {
        guard let root = window.contentView else { return [] }
        var tree: NSView?, list: NSView?, map: NSView?
        func walk(_ v: NSView) {
            if v.isHiddenOrHasHiddenAncestor { return }
            if tree == nil, v is TreeOutlineView { tree = v }
            if list == nil, let t = v as? NSTableView, !(v is NSOutlineView), t.enclosingScrollView is ExtensionScrollView { list = v }
            if map == nil, v is TreemapNSView { map = v }
            for s in v.subviews { walk(s) }
        }
        walk(root)
        return [tree, list, map].compactMap { $0 }
    }

    /// The pane index holding `responder`, if any.
    static func index(of responder: NSResponder?, in panes: [NSView]) -> Int? {
        guard let view = responder as? NSView else { return nil }
        return panes.firstIndex { view === $0 || view.isDescendant(of: $0) }
    }

    /// The next pane index, wrapping, from `current` (nil: focus is nowhere yet, so the first
    /// pane, or the last one going backwards).
    static func next(from current: Int?, count: Int, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return backwards ? count - 1 : 0 }
        return (current + (backwards ? count - 1 : 1)) % count
    }

    /// Handles Tab and Shift-Tab for the main window. Returns false to let the key through.
    static func handle(_ event: NSEvent, window: NSWindow) -> Bool {
        guard event.keyCode == tabKeyCode, event.window === window, window.attachedSheet == nil else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods.isEmpty || mods == .shift else { return false }
        let panes = panes(in: window)
        guard !panes.isEmpty else { return false }
        let responder = window.firstResponder
        let current = index(of: responder, in: panes)
        // Focus elsewhere (a text field, a button): leave Tab to the key view loop.
        if current == nil, let r = responder, r !== window, !(r is NSWindow), r !== window.contentView {
            return false
        }
        guard let n = next(from: current, count: panes.count, backwards: mods == .shift) else { return false }
        return window.makeFirstResponder(panes[n])
    }
}
