import AppKit
import DirStatCore
import SwiftUI
import UniformTypeIdentifiers

/// The main window: the start screen when nothing is loaded; otherwise the WinDirStat
/// arrangement (tree top left, extension list top right, treemap across the bottom) with
/// banners above and the status bar below. One window, one scan at a time; closing the
/// window quits (P1-11).
public struct MainWindowView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropTargeted = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if app.showsPanes {
                BannerStack()
            }
            ZStack {
                if app.showsPanes {
                    PaneLayout()
                        .transition(.opacity)
                } else {
                    StartScreen(isOverlay: false)
                        .transition(.opacity)
                }
                if app.showsPanes && app.isNewScanOverlayShown {
                    NewScanOverlay()
                        .transition(Motion.pop(reduceMotion))
                        .zIndex(1)
                }
                if dropTargeted {
                    DropHighlight()
                        .allowsHitTesting(false)
                        .zIndex(2)
                }
            }
            .overlay(alignment: .bottom) { ActionNoticeOverlay() }
            .overlay(alignment: .bottom) {
                if let t = app.toast {
                    ToastView(text: t)
                        .padding(.bottom, 18)
                }
            }
            if app.showsPanes {
                StatusBar()
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .animation(Motion.fade(0.22, reduceMotion), value: app.showsPanes)
        .animation(Motion.fade(0.16, reduceMotion), value: app.isNewScanOverlayShown)
        .animation(Motion.fade(0.2, reduceMotion), value: app.toast)
        .navigationTitle(app.rootDisplayName)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(isPresented: Binding(get: { app.isFullDiskAccessSheetShown },
                                    set: { shown in if !shown { app.dismissFullDiskAccessSheet(openSettings: false) } })) {
            FullDiskAccessSheet()
                .environment(app)
        }
        .background(WindowBridge(app: app))
        .background(FileActionsBridge(app: app))
        .onAppear { app.launch() }
    }

    private var subtitle: String {
        guard let root = app.root else { return "" }
        return (root.path as NSString).abbreviatingWithTildeInPath
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                app.showNewScan()
            } label: {
                Label("New Scan", systemImage: "plus")
            }
            .help("New Scan (⌘N)")
            Button {
                app.rescan()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .help("Rescan from scratch (⇧⌘R)")
            .disabled(!app.canRescan)
            Button {
                app.stop()
            } label: {
                Label(String(localized: "Stop", bundle: .l10n, comment: "Verb. Toolbar button that stops the scan."),
                      systemImage: "stop.fill")
            }
            .help("Stop the scan and keep what was found (⌘.)")
            .disabled(!app.canStop)
        }
        // The file actions mean nothing on the start screen.
        if app.showsPanes {
            FileActionToolbarItems(app: app)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let path = url?.path else { return }
            Task { @MainActor in app.handleDrop(path: path) }
        }
        return true
    }
}

/// The three panes in resizable, persistent split views.
private struct PaneLayout: View {
    @Environment(AppState.self) private var app

    var body: some View {
        PersistentSplitView(app: app, sideBySide: false, autosaveName: "MainWindow.Vertical", initialFraction: 0.52,
                            minFirst: 140, minSecond: 160) {
            PersistentSplitView(app: app, sideBySide: true, autosaveName: "MainWindow.Top", initialFraction: 0.64,
                                minFirst: 320, minSecond: 220) {
                TreePaneHost()
            } second: {
                ExtensionsPaneHost()
            }
        } second: {
            TreemapPaneHost()
        }
    }
}

/// Tree pane: live from the first listing through loaded.
private struct TreePaneHost: View {
    var body: some View {
        TreePane()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
    }
}

/// Extension pane: a quiet placeholder until the tree is loaded (P1-06).
private struct ExtensionsPaneHost: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if app.state.isLoaded {
                ExtensionsPane()
                    .transition(.opacity)
            } else {
                PanePlaceholder(symbol: "list.bullet.rectangle",
                                title: String(localized: "File types", bundle: .l10n,
                                              comment: "Title of the extension list's placeholder while scanning."),
                                detail: String(localized: "Every file type, its color in the treemap and its share appear here when the scan finishes.",
                                               bundle: .l10n, comment: "Extension list placeholder while scanning."))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .animation(Motion.fade(0.2, reduceMotion), value: app.state.isLoaded)
    }
}

/// Treemap pane: scan progress while scanning and finalizing, the treemap once loaded (P1-06).
/// The progress view fades out as the first frame fades in.
private struct TreemapPaneHost: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if app.state.isLoaded {
                TreemapPane()
                    .transition(.opacity)
            } else {
                ScanProgressView()
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(Motion.fade(0.2, reduceMotion), value: app.state.isLoaded)
    }
}

/// A quiet stand-in for a pane that has nothing to show yet.
struct PanePlaceholder: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
        }
        .padding()
        .accessibilityElement(children: .combine)
    }
}

/// Transitions, quick and purposeful; under Reduce Motion only dissolves remain (no scale or
/// slide), and they are shorter.
enum Motion {
    static func fade(_ duration: Double, _ reduceMotion: Bool) -> Animation {
        .easeInOut(duration: reduceMotion ? min(duration, 0.12) : duration)
    }

    /// An overlay appearing: a dissolve with a slight scale.
    static func pop(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985))
    }

    /// A banner or note sliding in from an edge.
    static func slide(_ edge: Edge, _ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

/// The start screen over the results (New Scan, P1-11). Escape or the close button dismisses it.
private struct NewScanOverlay: View {
    @Environment(AppState.self) private var app

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.black.opacity(0.22))
                .onTapGesture { app.dismissNewScan() }
            StartScreen(isOverlay: true)
                .frame(maxWidth: 640, maxHeight: 620)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.25), radius: 30, y: 10)
                .padding(28)
        }
    }
}

private struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [9, 6]))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.06)))
            .padding(8)
            .overlay {
                Label("Drop to scan", systemImage: "arrow.down.doc")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
            }
    }
}

// MARK: Window plumbing

/// Hooks the hosting `NSWindow`: closing the window quits the app (no prompt, even mid-scan,
/// P1-11), and bare Escape is routed through `AppState.handleEscape()` (P2-14).
private struct WindowBridge: NSViewRepresentable {
    let app: AppState

    func makeNSView(context: Context) -> BridgeView {
        let v = BridgeView()
        v.app = app
        return v
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.app = app
    }

    final class BridgeView: NSView {
        weak var app: AppState?
        private var keyMonitor: Any?
        private var closeObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, closeObserver == nil else { return }
            window.tabbingMode = .disallowed
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Cheap check off the key path first: only bare Escape and Tab are routed.
                guard event.keyCode == EscapeKeyFilter.escapeKeyCode || event.keyCode == PaneFocus.tabKeyCode else { return event }
                let ev = UncheckedEvent(event: event)
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let app = self.app, let window = self.window else { return false }
                    if ev.event.keyCode == PaneFocus.tabKeyCode {
                        return app.showsPanes && !app.isNewScanOverlayShown && PaneFocus.handle(ev.event, window: window)
                    }
                    return EscapeKeyFilter.shouldRoute(ev.event, mainWindow: window) && app.handleEscape()
                }
                return handled ? nil : event
            }
        }
    }
}

/// Local key monitors run on the main thread; this only carries the event into the
/// main-actor closure.
private struct UncheckedEvent: @unchecked Sendable {
    let event: NSEvent
}

/// Which key events count as a bare Escape for the main window.
enum EscapeKeyFilter {
    static let escapeKeyCode: UInt16 = 53

    @MainActor
    static func shouldRoute(_ event: NSEvent, mainWindow: NSWindow) -> Bool {
        guard event.keyCode == escapeKeyCode, event.window === mainWindow, mainWindow.attachedSheet == nil else {
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods.isEmpty else { return false }
        // Leave Escape to text editing (type-to-select fields, search fields).
        if mainWindow.firstResponder is NSText { return false }
        return true
    }
}
