import AppKit
@preconcurrency import Quartz

/// Quick Look for the selected item (P1-47, P2-14): Space (and Command-Y) toggles the shared
/// `QLPreviewPanel`; while it is open it follows the selection; Escape closes it first (the
/// shell's Escape routing asks `isQuickLookOpen`). The panel is ordered front without taking
/// key status, so arrow keys keep moving the selection in the tree or the treemap, as in Finder.
///
/// It is an `NSResponder` inserted after the main window in the responder chain, which is
/// where `QLPreviewPanel` looks for its controller.
@MainActor
final class QuickLookController: NSResponder, QuickLookControlling, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// The item to preview: the selected node's URL, or nil when nothing previewable is
    /// selected (no selection, a cloud-only item).
    var currentItem: () -> URL? = { nil }
    /// Where key events typed into the panel go (the main window).
    weak var window: NSWindow?

    private var shownURL: URL?

    override init() {
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: QuickLookControlling

    var isQuickLookOpen: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func closeQuickLook() {
        guard isQuickLookOpen else { return }
        QLPreviewPanel.shared().orderOut(nil)
    }

    // MARK: Control

    /// Inserts the controller right after `window` in the responder chain (once).
    func install(in window: NSWindow) {
        self.window = window
        var r: NSResponder? = window.nextResponder
        while let cur = r {
            if cur === self { return }
            r = cur.nextResponder
        }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    func open() {
        let panel = QLPreviewPanel.shared()!
        panel.updateController()
        if panel.dataSource == nil || !(panel.dataSource is QuickLookController) {
            // Not found in the responder chain (no window yet, tests): drive it directly.
            panel.dataSource = self
            panel.delegate = self
        }
        shownURL = currentItem()
        panel.reloadData()
        panel.orderFront(nil)
    }

    /// The selection (or the tree) changed: show the new item, if the panel is open.
    func selectionChanged() {
        guard isQuickLookOpen else { return }
        let url = currentItem()
        guard url != shownURL else { return }
        shownURL = url
        QLPreviewPanel.shared().reloadData()
    }

    // MARK: QLPreviewPanelController (informal protocol)

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        let p = SendablePanel(panel: panel)
        MainActor.assumeIsolated {
            p.panel.dataSource = self
            p.panel.delegate = self
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        let p = SendablePanel(panel: panel)
        MainActor.assumeIsolated {
            if p.panel.dataSource === self { p.panel.dataSource = nil }
            if p.panel.delegate === self { p.panel.delegate = nil }
        }
    }

    // MARK: Data source

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { shownURL == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url = MainActor.assumeIsolated { shownURL }
        return url.map { $0 as NSURL }
    }

    // MARK: Delegate

    /// Keys typed while the panel is key (the user clicked it) go to the main window, so the
    /// arrow keys still move the selection. Space and Escape are the panel's own (close).
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        let ev = SendableEvent(event: event)
        return MainActor.assumeIsolated {
            guard let window = self.window, let responder = window.firstResponder else { return false }
            switch ev.event.keyCode {
            case 49, 53: return false
            default:
                responder.keyDown(with: ev.event)
                return true
            }
        }
    }
}

struct SendablePanel: @unchecked Sendable {
    let panel: QLPreviewPanel
}

/// Carries an `NSEvent` into a main-actor closure (all of these run on the main thread).
struct SendableEvent: @unchecked Sendable {
    let event: NSEvent
}
