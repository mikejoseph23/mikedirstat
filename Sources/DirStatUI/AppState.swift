import AppKit
import DirStatCore
import Foundation
import Observation

/// The app's single source of state (main actor). Owns the scan state machine, the current
/// `ScanSession` and its `FileTree`, the one `SelectionModel`, preferences, recents, the
/// volume list and the Full Disk Access status.
///
/// Panes read it from the SwiftUI environment (`@Environment(AppState.self)`). The contract
/// for the tree, treemap and extension panes is summarized in `PaneContract.swift`.
@MainActor
@Observable
public final class AppState {
    // MARK: Scan state

    /// Idle, scanning, finalizing, loaded (complete or partial) or failed.
    public private(set) var state: ScanState = .idle
    /// The tree of the current scan. Readable from the moment scanning starts; nil when idle
    /// or failed. Node IDs never change for the life of a tree.
    public private(set) var tree: FileTree?
    /// The resolved root of the current scan (a symlink root shows its resolved path, P1-51).
    public private(set) var root: ScanRoot?
    /// Set once finalize has run.
    public private(set) var result: ScanResult?
    /// The latest progress snapshot, sampled about 4 times a second while scanning (P1-07).
    public private(set) var progress = ProgressSnapshot()
    /// True when no counter has moved for 10 seconds (P1-42).
    public private(set) var isStalled = false
    /// Increases on every refresh tick while scanning (about 4 Hz) and once when the state
    /// changes. Live panes (the tree) refresh their visible rows when it changes.
    public private(set) var refreshTick: UInt64 = 0
    /// Increases when a new scan (or rescan) starts. Milestone 13 clears its undo stack and
    /// "In Trash this session" chip when it changes (P1-50).
    public private(set) var scanGeneration = 0
    /// When the current scan started ("Scanned 14:32, 25 min ago", P1-49).
    public private(set) var scanStartedAt: Date?
    /// True when the root is a volume's mount point (determinate progress, coverage line).
    public private(set) var isVolumeRoot = false
    /// The root volume's used bytes, for volume-root scans (P1-07, P1-40).
    public private(set) var volumeUsedBytes: UInt64?
    /// False after the scanned volume went away with results loaded (P1-43). Actions fail
    /// gracefully until it is remounted; actions resolve by path, so they work again then.
    public private(set) var isRootVolumeConnected = true
    /// What a rescan carries over (P1-50). The tree pane restores `expandedPaths` and `sort`.
    public private(set) var restore: RescanRestore?

    // MARK: Chrome state

    /// The start screen is shown as an overlay over the current results (P1-11).
    public var isNewScanOverlayShown = false
    /// The first-run Full Disk Access sheet (P1-32).
    public var isFullDiskAccessSheetShown = false
    /// A scan that could not start while results are on screen (shown on the overlay).
    public private(set) var startError: ScanFailure?
    /// A short-lived message ("Drop a folder or volume").
    public private(set) var toast: String?
    /// Full Disk Access as of the last probe (launch and every scan start, P1-31, P1-35).
    public private(set) var fullDiskAccess: FullDiskAccessStatus = .unknown

    // MARK: Shared models

    public let selection = SelectionModel()
    public let preferences: Preferences
    public let recents: RecentRoots
    public let volumes = VolumeMonitor()
    /// Tree pane state the shell carries across a rescan (the sort also persists across launches).
    public let treeMemory: TreePaneMemory
    /// Installed by Milestone 13 so Escape can close Quick Look first (P2-14).
    @ObservationIgnored public weak var quickLook: QuickLookControlling?

    /// The shared size formatter, following the units preference live (P1-52).
    public var formatter: SizeFormatter { SizeFormatter(units: preferences.units) }

    // MARK: Private

    @ObservationIgnored private var launched = false
    @ObservationIgnored private var session: ScanSession?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var watchdog = StallWatchdog()
    @ObservationIgnored private var rootMountPoint: String?
    @ObservationIgnored private var startRequest = 0
    @ObservationIgnored private var toastClear: Task<Void, Never>?
    @ObservationIgnored private let probe: FullDiskAccessProbe
    @ObservationIgnored private let scanOptions: ScanOptions
    @ObservationIgnored private let usesTimer: Bool

    /// - Parameters:
    ///   - usesTimer: false in tests, which call `tick()` themselves.
    public init(defaults: UserDefaults = .standard, probe: FullDiskAccessProbe = FullDiskAccessProbe(),
                scanOptions: ScanOptions = ScanOptions(), usesTimer: Bool = true) {
        preferences = Preferences(defaults: defaults)
        recents = RecentRoots(defaults: defaults)
        treeMemory = TreePaneMemory(defaults: defaults)
        self.probe = probe
        self.scanOptions = scanOptions
        self.usesTimer = usesTimer
        fullDiskAccess = probe.run()
        volumes.onChange = { [weak self] in self?.checkRootVolume() }
    }

    /// Launch: start watching volumes and decide on the first-run sheet (shown once, only
    /// when access is missing; after that only the status bar item remains, P1-32, P1-35).
    public func launch() {
        guard !launched else { return }
        launched = true
        if let look = preferences.defaults.string(forKey: "MDSAppearance") {
            NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        }
        volumes.start()
        fullDiskAccess = probe.run()
        // Run from the DMG or translocated: ask once to be moved first (P1-37). The alert waits
        // for the window to be on screen; the first-run sheet follows it.
        if !preferences.launchLocationAlertShown && launchLocationNeedsMove() {
            Task { @MainActor in
                await Task.yield()
                switch self.presentLaunchLocationAlert() {
                case .quit:
                    NSApp.terminate(nil)
                    return
                case .continueAnyway:
                    self.preferences.launchLocationAlertShown = true
                    self.finishLaunch()
                }
            }
        } else {
            finishLaunch()
        }
    }

    /// The rest of launch: the first-run sheet and the dev auto-scan.
    private func finishLaunch() {
        if !fullDiskAccess.isGranted && !preferences.fullDiskAccessSheetShown {
            isFullDiskAccessSheetShown = true
        }
        if let auto = preferences.defaults.string(forKey: "MDSAutoScanPath"), !auto.isEmpty {
            scan(path: auto)
        }
    }

    /// The launch location check and its alert (injectable for tests).
    @ObservationIgnored public var launchLocationNeedsMove: () -> Bool = LaunchLocation.currentBundleNeedsMove
    @ObservationIgnored public var presentLaunchLocationAlert: @MainActor () -> LaunchLocation.Choice = LaunchLocation.runAlert

    // MARK: Derived state

    /// Trash, Undo and anything else that mutates the tree: only when loaded and the volume
    /// is connected (P1-05, P2-09, P1-43).
    public var canMutate: Bool { state.isLoaded && isRootVolumeConnected }
    /// Zoom commands: only when loaded (P1-19).
    public var canZoom: Bool { state.isLoaded }
    public var canStop: Bool { state.isScanning }
    public var canRescan: Bool { root != nil && !state.isFinalizing }
    /// The window shows panes (a tree exists) rather than the start screen.
    public var showsPanes: Bool { state.hasTree && tree != nil }

    /// The root's display name for the window title.
    public var rootDisplayName: String {
        guard let root else { return "MikeDirStat" }
        if let v = VolumeInfo.isMountPoint(root.path) ? volumes.volumes.first(where: { $0.path == root.path }) : nil {
            return v.name
        }
        return root.path == "/" ? "/" : (root.path as NSString).lastPathComponent
    }

    /// The determinate fraction for a volume-root scan, else nil (P1-07).
    public var progressFraction: Double? {
        guard state.isScanning else { return state.isFinalizing && isVolumeRoot ? ProgressFraction.clamp : nil }
        return ProgressFraction.fraction(bytesScanned: progress.bytes, volumeUsedBytes: isVolumeRoot ? volumeUsedBytes : nil)
    }

    /// Inaccessible folders by cause: live counters while scanning, the result once loaded.
    public var inaccessibleNotes: [InaccessibleNote] {
        let (p, a, o): (Int, Int, Int)
        if let r = result {
            (p, a, o) = (r.inaccessiblePrivacy, r.inaccessiblePermissions, r.inaccessibleOther)
        } else {
            (p, a, o) = (progress.inaccessiblePrivacy, progress.inaccessiblePermissions, progress.inaccessibleOther)
        }
        return StatusWording.inaccessibleNotes(privacy: p, permissions: a, other: o, access: fullDiskAccess)
    }

    // MARK: Starting a scan

    /// Scans a folder or volume: the start screen, Choose Folder, recents and drops all come
    /// here. The root is opened once off the main thread first, so a macOS consent prompt for
    /// a protected root never blocks the window. A running scan is stopped and discarded only
    /// when the new one actually starts (P1-11).
    public func scan(path: String, restore: RescanRestore? = nil) {
        startRequest += 1
        let request = startRequest
        Task {
            await Task.detached(priority: .userInitiated) { AppState.preflight(path) }.value
            guard request == self.startRequest else { return }
            self.startScan(path: path, restore: restore)
        }
    }

    /// Opens and closes the root once (off the main thread), so a consent prompt is answered
    /// before `ScanSession` opens it on the main actor.
    nonisolated static func preflight(_ path: String) {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd >= 0 { close(fd) }
    }

    /// Starts a scan synchronously (no preflight). Returns false when the root could not be
    /// opened; the failure is then shown on the start screen or overlay.
    @discardableResult
    public func startScan(path: String, restore: RescanRestore? = nil) -> Bool {
        fullDiskAccess = probe.run()
        let newSession: ScanSession
        do {
            newSession = try ScanSession(path: path, options: scanOptions)
        } catch {
            let failure = (error as? ScanRootError).map(ScanFailure.init) ?? .rootMissing(path)
            if state.hasTree {
                // Results (or a running scan) stay; the overlay shows why nothing started.
                startError = failure
                isNewScanOverlayShown = true
            } else {
                startError = nil
                apply(.startFailed(failure))
            }
            return false
        }
        discardCurrentScan()
        session = newSession
        tree = newSession.tree
        root = newSession.root
        result = nil
        progress = ProgressSnapshot()
        isStalled = false
        watchdog = StallWatchdog()
        selection.reset(tree: newSession.tree)
        treeMemory.expanded = []
        if let sort = restore?.sort { treeMemory.sort = sort }
        self.restore = restore
        scanGeneration += 1
        startError = nil
        isNewScanOverlayShown = false
        rootMountPoint = VolumeInfo.mountPoint(of: newSession.root.path)
        isVolumeRoot = rootMountPoint == newSession.root.path
        volumeUsedBytes = isVolumeRoot ? VolumeInfo.mountedVolume(at: newSession.root.path)?.usedBytes : nil
        isRootVolumeConnected = true
        recents.add(newSession.root.path)
        scanStartedAt = Date()
        newSession.start()
        apply(.started)
        tickCount = 0
        startTimer()
        return true
    }

    /// Rescan (full): the old tree is discarded when the rescan starts and the new one fills
    /// in progressively. The selection, expanded folders, sort order and zoom root carry
    /// over by path; the highlight, undo stack and Trash chip are cleared (P1-50).
    public func rescan() {
        guard canRescan, let root, let tree else {
            if let f = state.failure { scan(path: f.path) }
            return
        }
        scan(path: root.path, restore: captureRestore(from: tree))
    }

    func captureRestore(from tree: FileTree) -> RescanRestore {
        let alive = { (id: NodeID) in Int(id) < tree.count && tree.isVisible(id) }
        return RescanRestore(
            selectedPath: selection.selected.flatMap { alive($0) ? tree.path(of: $0) : nil },
            expandedPaths: treeMemory.expanded.filter(alive).sorted().map { tree.path(of: $0) },
            sort: treeMemory.sort,
            zoomRootPath: selection.zoomRoot != 0 && alive(selection.zoomRoot) ? tree.path(of: selection.zoomRoot) : nil)
    }

    private func discardCurrentScan() {
        stopTimer()
        session?.stop()
        session = nil
        tree = nil
        root = nil
        result = nil
        restore = nil
        selection.reset(tree: nil)
    }

    // MARK: Stopping

    /// Stops the scan (toolbar Stop, Stop Scan menu item, Command-Period; never bare Escape,
    /// P1-10). Partial results are kept and go through finalize into loaded (partial). If not
    /// even the root was listed there is nothing to keep, and the start screen returns (P1-09).
    public func stop() {
        guard state.isScanning, let session else { return }
        session.stop()
        let listedAny = session.tree.directoryState(0) != .pending
        apply(.stopRequested(listedAny: listedAny))
        if listedAny {
            scheduleFinalize()
        } else {
            discardCurrentScan()
        }
    }

    // MARK: Ticking

    private func startTimer() {
        guard usesTimer else { return }
        stopTimer()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes: keep merging during mouse tracking and live resize.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// One timer tick (20 Hz): merge completed listings within the session's budget; every
    /// fifth tick, sample progress, run the stall watchdog and bump `refreshTick`.
    public func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard state.isScanning, let session else { return }
        let report = session.drain()
        tickCount += 1
        if tickCount % 5 == 1 || report.ended {
            sampleProgress(session, now: now)
        }
        if report.ended {
            stopTimer()
            apply(.ended)
            scheduleFinalize()
        }
    }

    private func sampleProgress(_ session: ScanSession, now: TimeInterval) {
        progress = ProgressSnapshot(session.progress)
        if watchdog.observe(progress, now: now) { isStalled = watchdog.isStalled }
        resolvePendingSelection()
        refreshTick &+= 1
    }

    /// Restores the remembered selection as soon as its node appears (P2-13).
    private func resolvePendingSelection() {
        guard let path = restore?.selectedPath, let tree, selection.selected == nil else { return }
        if let id = tree.node(atPath: path) {
            selection.select(id, origin: .restore)
            restore?.selectedPath = nil
        }
    }

    // MARK: Finalize

    private func scheduleFinalize() {
        stopTimer()
        let gen = scanGeneration
        // Next run loop turn, so the finalizing state is on screen while it runs.
        Task { @MainActor in
            await Task.yield()
            guard gen == self.scanGeneration else { return }
            self.finalizeNow()
        }
    }

    /// Runs finalize (hard link owners, `sizeOrder`, extension stats, palette) and moves to
    /// loaded, or to failed when there is nothing to show.
    func finalizeNow() {
        guard state.isFinalizing, let session else { return }
        let r = session.finalize()
        result = r
        progress = ProgressSnapshot(session.progress)
        isStalled = false
        let nothing = AppState.nothingToShow(result: r, tree: session.tree)
        apply(.finalized(endReason: r.endReason, nothingToShow: nothing))
        if nothing != nil {
            let keepRestore = restore
            discardCurrentScan()
            restore = keepRestore
            return
        }
        resolvePendingSelection()
        if let z = restore?.zoomRootPath, let id = RescanRestore.deepestExisting(z, in: session.tree),
           session.tree.isDirectory(id) {
            selection.zoom(to: id, origin: .restore)
        }
        restore?.selectedPath = nil
        refreshTick &+= 1
    }

    /// A finalized scan with nothing to show: the root itself could not be read, or it holds
    /// nothing at all.
    static func nothingToShow(result r: ScanResult, tree: FileTree) -> ScanFailure? {
        if let cause = tree.inaccessibleCause(0) {
            switch cause {
            case .privacy: return .cannotRead(r.root.path, errno: EPERM)
            case .permissions: return .unreadable(r.root.path, errno: EACCES)
            case .other(let e): return e == ENOENT ? .rootMissing(r.root.path) : .unreadable(r.root.path, errno: e)
            }
        }
        if r.itemCount == 0 && r.isComplete { return .empty(r.root.path) }
        return nil
    }

    /// Milestone 13 calls this after a detach or reattach so the status bar and live views
    /// pick up the new totals.
    public func noteTreeMutated() {
        refreshTick &+= 1
    }

    private func apply(_ event: ScanEvent) {
        if let next = ScanStateMachine.next(state, event), next != state {
            state = next
            refreshTick &+= 1
        }
    }

    // MARK: New Scan overlay, Escape, drops

    /// New Scan (Command-N): the start screen over the current results. Nothing is
    /// discarded until a new scan starts (P1-11).
    public func showNewScan() {
        startError = nil
        if state.hasTree {
            volumes.refreshInBackground()
            isNewScanOverlayShown = true
        } else if state.failure != nil {
            state = .idle
        }
    }

    public func dismissNewScan() {
        isNewScanOverlayShown = false
        startError = nil
    }

    /// Bare Escape (P2-14). Returns false when it did nothing, so the key can pass through.
    @discardableResult
    public func handleEscape() -> Bool {
        let action = EscapeRouter.route(quickLookOpen: quickLook?.isQuickLookOpen ?? false,
                                        overlayOpen: isNewScanOverlayShown,
                                        highlightSet: selection.highlightedExtension != nil)
        switch action {
        case .closeQuickLook: quickLook?.closeQuickLook()
        case .dismissNewScanOverlay: dismissNewScan()
        case .clearHighlight: selection.setHighlight(nil, origin: .shell)
        case .none: return false
        }
        return true
    }

    /// A folder, volume or package dropped on the window starts scanning at once; a file is
    /// refused (P1-51).
    public func handleDrop(path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else {
            showToast(String(localized: "That item is no longer there", bundle: .l10n,
                                     comment: "Toast after a drop: the dropped item was removed before it could be scanned."))
            return
        }
        guard st.st_mode & S_IFMT == S_IFDIR else {
            showToast(String(localized: "Drop a folder or volume", bundle: .l10n,
                                     comment: "Toast after a file (not a folder) was dropped on the window."))
            return
        }
        scan(path: path)
    }

    /// A recent root: scanned when it exists, removed from the list when it does not (P1-51).
    public func openRecent(_ entry: RecentRoots.Entry) {
        if entry.exists {
            scan(path: entry.path)
        } else {
            recents.remove(entry.path)
            showToast(String(localized: "\(entry.name) is no longer available", bundle: .l10n,
                             comment: "Toast after clicking a recent folder that no longer exists. %@ is its name."))
        }
    }

    /// Choose Folder… (`NSOpenPanel`).
    public func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Scan", bundle: .l10n, comment: "Verb. Default button of the Choose Folder panel.")
        panel.message = String(localized: "Choose a folder or volume to scan", bundle: .l10n,
                                 comment: "Message at the top of the Choose Folder panel.")
        if let last = recents.paths.first { panel.directoryURL = URL(fileURLWithPath: last).deletingLastPathComponent() }
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.scan(path: url.path)
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    public func showToast(_ text: String) {
        toast = text
        toastClear?.cancel()
        toastClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: Full Disk Access

    /// Dismisses the first-run sheet for good.
    public func dismissFullDiskAccessSheet(openSettings: Bool) {
        isFullDiskAccessSheetShown = false
        preferences.fullDiskAccessSheetShown = true
        if openSettings { FullDiskAccessProbe.openSystemSettings() }
    }

    public func reprobeFullDiskAccess() {
        fullDiskAccess = probe.run()
    }

    // MARK: Volume gone after load (P1-43)

    /// Called on every mount, unmount and rename. A scan in progress handles its own volume
    /// going away (P1-41); with results loaded the tree stays and a banner explains.
    func checkRootVolume() {
        guard let root, state.isLoaded else { return }
        isRootVolumeConnected = AppState.isReachable(root.path, mountPoint: rootMountPoint)
    }

    nonisolated static func isReachable(_ path: String, mountPoint: String?) -> Bool {
        guard Darwin.access(path, F_OK) == 0 else { return false }
        guard let mp = mountPoint else { return true }
        return VolumeInfo.mountPoint(of: path) == mp
    }
}
