import AppKit
import DirStatCore
import SwiftUI

// MARK: Toolbar

/// The file actions in the toolbar: Reveal in Finder, Quick Look, Copy Path, Move to Trash,
/// and Zoom Out / Zoom In. Enabled from the same `FileActions.availability(_:)` as the menus;
/// a disabled button's tooltip says why.
public struct FileActionToolbarItems: ToolbarContent {
    let app: AppState

    public init(app: AppState) {
        self.app = app
    }

    public var body: some ToolbarContent {
        let a = app.actions
        ToolbarItemGroup(placement: .primaryAction) {
            ActionToolbarButton(actions: a, action: .zoomOut, title: ActionTitle.zoomOut, symbol: "minus.magnifyingglass", shortcut: "⌘−")
            ActionToolbarButton(actions: a, action: .zoomIn, title: ActionTitle.zoomIn, symbol: "plus.magnifyingglass", shortcut: "⌘+")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ActionToolbarButton(actions: a, action: .revealInFinder, title: ActionTitle.revealInFinder, symbol: "folder", shortcut: "⌘R")
            ActionToolbarButton(actions: a, action: .quickLook, title: ActionTitle.quickLook, symbol: "eye",
                                shortcut: String(localized: "Space", bundle: .l10n, comment: "Name of the Space bar key, shown in a tooltip as the shortcut."))
            ActionToolbarButton(actions: a, action: .copyPath, title: ActionTitle.copyPath, symbol: "doc.on.clipboard", shortcut: "⌥⌘C")
            ActionToolbarButton(actions: a, action: .moveToTrash, title: ActionTitle.moveToTrash, symbol: "trash", shortcut: "⌘⌫")
        }
    }
}

struct ActionToolbarButton: View {
    let actions: FileActions
    let action: FileAction
    let title: String
    let symbol: String
    let shortcut: String

    var body: some View {
        let availability = actions.availability(action)
        Button {
            actions.perform(action)
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(!availability.isEnabled)
        .help(help(reason: availability.reason))
    }

    /// "Title: why it is disabled", or "Title (shortcut)": compositions, not keys.
    private func help(reason: String?) -> String {
        if let reason { return "\(title): \(reason)" }
        return "\(title) (\(shortcut))"
    }
}

// MARK: Status bar chip

/// "In Trash this session: 1.2 GB" with Open Trash (P1-23, P2-15). Moving to the Trash frees
/// nothing until the Trash is emptied; the chip says how much will come back.
public struct TrashChip: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        let a = app.actions
        if a.showsChip {
            HStack(spacing: 4) {
                Image(systemName: "trash")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(ActionWording.chip(app.formatter.string(a.chipBytes)))
                    .monospacedDigit()
                Button("Open Trash") { a.openTrash() }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
            }
            .help(ActionWording.chipHelp)
        }
    }
}

// MARK: Notices

/// The note after an action, at the bottom of the window: what did not free space, an item
/// that was gone, a failure with "Show in Trash".
public struct ActionNoticeOverlay: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        let a = app.actions
        if let n = a.notice {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: n.kind == .failure ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(n.kind == .failure ? .orange : .secondary)
                Text(n.text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460, alignment: .leading)
                if let b = n.button {
                    Button(title(b)) { a.run(b) }
                        .controlSize(.small)
                }
                Button {
                    a.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(Text("Dismiss", comment: "Tooltip of the close button of the note after an action."))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .padding(.bottom, 18)
            .padding(.horizontal, 16)
            .transition(Motion.slide(.bottom, reduceMotion))
            .id(n.id)
        }
    }

    private func title(_ b: ActionNotice.Button) -> String {
        switch b {
        case .showInTrash: return String(localized: "Show in Trash", bundle: .l10n,
                                         comment: "Button in the note after a failed action: shows the item in the Trash.")
        }
    }
}

// MARK: Window hookup

/// Hooks the main window for the actions: puts the Quick Look controller in the responder
/// chain, and routes Space (Quick Look, from the tree and the treemap) and Command-= (Zoom In,
/// the unshifted Command-Plus) through a local key monitor. Command-Delete, Command-R and the
/// rest are menu key equivalents.
public struct FileActionsBridge: NSViewRepresentable {
    let app: AppState

    public init(app: AppState) {
        self.app = app
    }

    public func makeNSView(context: Context) -> BridgeView {
        let v = BridgeView()
        v.app = app
        return v
    }

    public func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.app = app
    }

    public final class BridgeView: NSView {
        weak var app: AppState?
        private var keyMonitor: Any?

        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let app else { return }
            let actions = app.actions
            actions.playsSounds = true
            actions.quickLook.install(in: window)
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard ActionKeyFilter.isCandidate(event) else { return event }
                let ev = SendableEvent(event: event)
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let app = self.app, let window = self.window else { return false }
                    return ActionKeyFilter.handle(ev.event, window: window, app: app)
                }
                return handled ? nil : event
            }
        }

        override public func removeFromSuperview() {
            if let m = keyMonitor { NSEvent.removeMonitor(m) }
            keyMonitor = nil
            super.removeFromSuperview()
        }
    }
}

/// The keys the actions take before the responder chain.
enum ActionKeyFilter {
    static let spaceKeyCode: UInt16 = 49
    static let equalsKeyCode: UInt16 = 24

    /// Cheap check on every key press.
    static func isCandidate(_ event: NSEvent) -> Bool {
        event.keyCode == spaceKeyCode || event.keyCode == equalsKeyCode
    }

    enum Command: Equatable {
        case toggleQuickLook
        case zoomIn
    }

    /// What a key press means for the main window, or nil to let it through. Space toggles Quick
    /// Look (each press, not key repeat); Command-= is Zoom In. Text editing keeps its keys.
    @MainActor
    static func command(for event: NSEvent, window: NSWindow) -> Command? {
        guard event.window === window, window.attachedSheet == nil else { return nil }
        if window.firstResponder is NSText { return nil }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case spaceKeyCode where mods.isEmpty && !event.isARepeat:
            return .toggleQuickLook
        case equalsKeyCode where mods == .command:
            return .zoomIn
        default:
            return nil
        }
    }

    @MainActor
    static func handle(_ event: NSEvent, window: NSWindow, app: AppState) -> Bool {
        guard let cmd = command(for: event, window: window) else { return false }
        let a = app.actions
        switch cmd {
        case .toggleQuickLook:
            guard a.quickLook.isQuickLookOpen || a.isEnabled(.quickLook) else { return false }
            a.toggleQuickLook()
            return true
        case .zoomIn:
            guard a.isEnabled(.zoomIn) else { return false }
            a.perform(.zoomIn)
            return true
        }
    }
}
