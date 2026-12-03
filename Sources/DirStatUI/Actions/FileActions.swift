import AppKit
import DirStatCore
import Foundation
import Observation

/// One trashed item on the undo stack (P1-21, P2-06): the trash call's resulting URL, the
/// original path and the node ID. It is the `NSUndoManager` target, so dropping an entry is
/// `removeAllActions(withTarget:)` on both stacks.
@MainActor
final class TrashEntry {
    enum State {
        /// In the Trash; its Undo is on the undo stack.
        case trashed
        /// Put back; its Redo is on the redo stack.
        case restored
    }

    let node: NodeID
    let name: String
    let originalPath: String
    let isDirectory: Bool
    var trashURL: URL?
    /// What this trash added to the "In Trash this session" chip.
    var chipBytes: UInt64 = 0
    var state = State.trashed

    init(node: NodeID, name: String, originalPath: String, isDirectory: Bool) {
        self.node = node
        self.name = name
        self.originalPath = originalPath
        self.isDirectory = isDirectory
    }
}

/// A short note shown at the bottom of the window after an action (a failure, a hard link
/// that freed nothing, an item that was gone). Optionally with one button.
public struct ActionNotice: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        case info
        case failure
    }

    public enum Button: Sendable, Equatable {
        /// Reveals the item in the Trash (or opens the Trash when it is no longer there).
        case showInTrash(URL)
    }

    public let id: Int
    public let text: String
    public let kind: Kind
    public let button: Button?
}

/// The action layer (Milestone 13): one controller per `AppState`, driven by `SelectionModel`,
/// behind the menu bar, the tree and treemap context menus and the toolbar. Reveal in Finder,
/// Quick Look, Copy Path, Move to Trash with Undo and Redo, and the zoom commands.
///
/// - Availability by scan state (P1-05, P2-09): Reveal, Quick Look and Copy Path work while
///   scanning; Trash, Undo, Redo and zoom need a loaded tree (complete or partial).
/// - Disk operations run through `NSFileCoordinator` on one serial background queue; the model
///   is updated on the main actor when they complete; Trash, Undo and Redo are disabled while
///   one is in flight (P1-30, P2-06).
/// - The undo stack is unlimited, last in first out, and belongs to the loaded tree: it is
///   cleared silently when a new scan or rescan starts (P1-22).
@MainActor
@Observable
public final class FileActions {
    @ObservationIgnored public private(set) weak var app: AppState?
    /// Undo and Redo of Move to Trash. The Edit menu's Undo and Redo items drive it.
    @ObservationIgnored public let undoManager = UndoManager()
    @ObservationIgnored let ops: FileOperating
    @ObservationIgnored private let queue = DispatchQueue(label: "com.interappdev.mikedirstat.file-actions", qos: .userInitiated)
    @ObservationIgnored let quickLook = QuickLookController()
    /// Plays Finder's "move to trash" sound (off in tests).
    @ObservationIgnored public var playsSounds = false

    /// A trash or restore is in flight.
    public private(set) var isBusy = false
    /// Bytes moved to the Trash this session that will come back when the Trash is emptied
    /// (P1-23, P2-15).
    public private(set) var trashedBytes: UInt64 = 0
    /// Items in the Trash this session (trashed and not put back).
    public private(set) var trashedCount = 0
    /// The Trash folder of the last trashed item's volume (Open Trash).
    public private(set) var lastTrashFolder: URL?
    /// The note on screen, if any.
    public private(set) var notice: ActionNotice?
    /// Bumps whenever the undo stacks change, so menus re-read the titles.
    public private(set) var undoRevision = 0

    /// The most recent operation (for tests and for callers that want to wait).
    @ObservationIgnored public private(set) var lastTask: Task<Void, Never>?

    @ObservationIgnored private var tree: FileTree?
    @ObservationIgnored private(set) var facts = VolumeFacts(mountPoint: nil)
    @ObservationIgnored private var readOnly: [NodeID: Bool] = [:]
    @ObservationIgnored private var readOnlyTree: ObjectIdentifier?
    @ObservationIgnored private var entries: [TrashEntry] = []
    @ObservationIgnored private var noticeSerial = 0
    @ObservationIgnored private var noticeClear: Task<Void, Never>?

    init(app: AppState, ops: FileOperating = SystemFileOperations()) {
        self.app = app
        self.ops = ops
        undoManager.groupsByEvent = false
        undoManager.levelsOfUndo = 0
        quickLook.currentItem = { [weak self] in self?.quickLookURL() }
        app.quickLook = quickLook
        observeApp()
    }

    // MARK: Per-tree state

    /// Clears the undo stack, the chip and the caches when the tree changes (new scan, rescan).
    /// The trashed items stay in the Trash.
    func syncTree() {
        guard let app, app.tree !== tree else { return }
        tree = app.tree
        undoManager.removeAllActions()
        entries.removeAll()
        trashedBytes = 0
        trashedCount = 0
        lastTrashFolder = nil
        facts = VolumeFacts(mountPoint: tree.flatMap { VolumeInfo.mountPoint(of: $0.rootPath) })
        undoRevision &+= 1
        quickLook.selectionChanged()
    }

    /// Follows the tree (new scan), the selection (Quick Look) and mutations.
    private func observeApp() {
        guard let app else { return }
        withObservationTracking {
            _ = app.tree
            _ = app.scanGeneration
            _ = app.selection.selected
            _ = app.refreshTick
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.syncTree()
                self.quickLook.selectionChanged()
                self.observeApp()
            }
        }
    }

    /// The chip's value for the tree on screen (zero right after a new scan starts).
    /// (Observable values are read before any early return, so a view showing the chip
    /// depends on them even when it first rendered before the tree was synced.)
    public var chipBytes: UInt64 {
        let bytes = trashedBytes
        _ = undoRevision
        guard let app, app.tree === tree else { return 0 }
        return bytes
    }

    public var showsChip: Bool {
        let count = trashedCount
        _ = undoRevision
        guard let app, app.tree === tree, app.state.isLoaded else { return false }
        return count > 0
    }

    // MARK: Availability

    private var selectedNode: NodeID? {
        guard let app, let tree = app.tree, let id = app.selection.selected, Int(id) < tree.count, tree.isVisible(id) else {
            return nil
        }
        return id
    }

    /// Whether `action` can run now, with the reason when it cannot (tooltips).
    public func availability(_ action: FileAction) -> ActionAvailability {
        _ = undoRevision
        guard let app, let tree = app.tree, app.state.hasTree else { return .disabled(nil) }
        if app.isNewScanOverlayShown { return .disabled(nil) }
        switch action {
        case .revealInFinder, .copyPath:
            return selectedNode == nil ? .disabled(ActionRules.noSelectionReason) : .enabled
        case .quickLook:
            guard let id = selectedNode else { return .disabled(ActionRules.noSelectionReason) }
            if let r = ActionRules.quickLookRefusal(id, in: tree) { return .disabled(r) }
            return .enabled
        case .moveToTrash:
            return trashAvailability(selectedNode, in: tree)
        case .undo, .redo:
            if let r = mutationRefusal() { return .disabled(r) }
            // The stack belongs to the tree it was built on (cleared when a new scan starts).
            guard app.tree === self.tree else { return .disabled(nil) }
            let can = action == .undo ? undoManager.canUndo : undoManager.canRedo
            return can ? .enabled : .disabled(nil)
        case .zoomIn:
            return app.canZoomTreemapIn ? .enabled : .disabled(app.canZoom ? nil : ActionRules.notLoadedReason)
        case .zoomOut:
            return app.canZoomTreemapOut ? .enabled : .disabled(app.canZoom ? nil : ActionRules.notLoadedReason)
        case .resetZoom:
            return app.canResetTreemapZoom ? .enabled : .disabled(app.canZoom ? nil : ActionRules.notLoadedReason)
        case .zoomToFolder:
            return zoomToFolderTarget != nil ? .enabled : .disabled(app.canZoom ? nil : ActionRules.notLoadedReason)
        }
    }

    public func isEnabled(_ action: FileAction) -> Bool { availability(action).isEnabled }

    /// Why nothing may mutate the tree now: not loaded, volume gone, or an operation in flight.
    private func mutationRefusal() -> String? {
        guard let app else { return ActionRules.notLoadedReason }
        if !app.state.isLoaded { return ActionRules.notLoadedReason }
        if !app.isRootVolumeConnected { return ActionRules.volumeGoneReason }
        if isBusy { return ActionRules.busyReason }
        return nil
    }

    /// Move to Trash for `id` (P1-24, P1-29, P1-47).
    func trashAvailability(_ id: NodeID?, in tree: FileTree) -> ActionAvailability {
        if let r = mutationRefusal() { return .disabled(r) }
        guard let id else { return .disabled(ActionRules.noSelectionReason) }
        if let r = ActionRules.trashRefusal(id, in: tree, facts: facts) { return .disabled(r) }
        if isOnReadOnlyVolume(id, in: tree) { return .disabled(ActionRules.readOnlyReason) }
        return .enabled
    }

    /// Read-only volumes are detected up front with `statfs` on the item's folder, cached per
    /// folder (the root `/` is read-only while its firmlinked folders are not).
    private func isOnReadOnlyVolume(_ id: NodeID, in tree: FileTree) -> Bool {
        if readOnlyTree != ObjectIdentifier(tree) {
            readOnly.removeAll()
            readOnlyTree = ObjectIdentifier(tree)
        }
        let folder = tree.parent[Int(id)]
        if let hit = readOnly[folder] { return hit }
        let ro = ActionRules.isReadOnly(tree.path(of: folder))
        readOnly[folder] = ro
        return ro
    }

    /// The menu title of Quick Look: "Quick Look “name”", as in Finder.
    public var quickLookTitle: String {
        guard let app, let tree = app.tree, let id = selectedNode else {
            return String(localized: "Quick Look", bundle: .l10n, comment: "Menu item with nothing selected (the macOS feature name).")
        }
        return String(localized: "Quick Look \(ActionWording.quoted(tree.name(id)))", bundle: .l10n,
                      comment: "Menu item, as in Finder. %@ is the selected item's name in quotation marks, such as “Photos”.")
    }

    public var undoTitle: String {
        _ = undoRevision
        return undoManager.canUndo ? undoManager.undoMenuItemTitle
            : String(localized: "Undo", bundle: .l10n, comment: "Edit menu item when there is nothing to undo (verb).")
    }

    public var redoTitle: String {
        _ = undoRevision
        return undoManager.canRedo ? undoManager.redoMenuItemTitle
            : String(localized: "Redo", bundle: .l10n, comment: "Edit menu item when there is nothing to redo (verb).")
    }

    /// The folder "Zoom Treemap to Folder" goes to: the selected folder, or a file's folder.
    var zoomToFolderTarget: NodeID? {
        guard let app else { return nil }
        return app.treemapZoomInTarget
    }

    // MARK: Perform

    /// Runs `action` if it is available. Menus, context menus and the toolbar call this.
    public func perform(_ action: FileAction) {
        guard isEnabled(action) else { return }
        switch action {
        case .revealInFinder: revealInFinder()
        case .quickLook: toggleQuickLook()
        case .copyPath: copyPath()
        case .moveToTrash: moveToTrash()
        case .undo: undo()
        case .redo: redo()
        case .zoomIn: app?.zoomTreemapIn(origin: .command)
        case .zoomOut: app?.zoomTreemapOut(origin: .command)
        case .resetZoom: app?.resetTreemapZoom(origin: .command)
        case .zoomToFolder:
            if let t = zoomToFolderTarget { app?.zoomTreemap(to: t, origin: .command) }
        }
    }

    // MARK: Reveal, Copy Path, Quick Look

    /// Reveal in Finder (Command-R): Finder opens with the item selected.
    @discardableResult
    public func revealInFinder(_ node: NodeID? = nil) -> Task<Void, Never>? {
        syncTree()
        guard let app, let tree = app.tree, let id = node ?? selectedNode else { return nil }
        let path = tree.path(of: id)
        return track(Task { [weak self] in
            guard let self, await self.ensurePresent(id, in: tree) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        })
    }

    /// Copy Path (Option-Command-C): the POSIX path as plain text.
    @discardableResult
    public func copyPath(_ node: NodeID? = nil, to pasteboard: NSPasteboard = .general) -> Task<Void, Never>? {
        syncTree()
        guard let app, let tree = app.tree, let id = node ?? selectedNode else { return nil }
        let path = tree.path(of: id)
        return track(Task { [weak self] in
            guard let self, await self.ensurePresent(id, in: tree) else { return }
            pasteboard.clearContents()
            pasteboard.setString(path, forType: .string)
        })
    }

    /// Space or Command-Y: opens Quick Look on the selection, or closes it.
    @discardableResult
    public func toggleQuickLook() -> Task<Void, Never>? {
        if quickLook.isQuickLookOpen {
            quickLook.closeQuickLook()
            return nil
        }
        syncTree()
        guard isEnabled(.quickLook), let app, let tree = app.tree, let id = selectedNode else { return nil }
        return track(Task { [weak self] in
            guard let self, await self.ensurePresent(id, in: tree) else { return }
            self.quickLook.open()
        })
    }

    /// The URL Quick Look shows: the selected item, unless it is cloud-only (P1-47).
    func quickLookURL() -> URL? {
        guard let app, let tree = app.tree, let id = selectedNode, ActionRules.quickLookRefusal(id, in: tree) == nil else {
            return nil
        }
        return URL(fileURLWithPath: tree.path(of: id))
    }

    // MARK: Move to Trash

    /// Move to Trash (Command-Delete), no confirmation (P1-26): a key-repeat event is ignored,
    /// so each trash needs its own key press.
    @discardableResult
    public func moveToTrash(_ node: NodeID? = nil, event: NSEvent? = NSApp?.currentEvent) -> Task<Void, Never>? {
        if ActionRules.isKeyRepeat(event) { return nil }
        syncTree()
        guard let app, let tree = app.tree, let id = node ?? selectedNode,
              trashAvailability(id, in: tree).isEnabled else { return nil }
        return track(startTrash(id, in: tree, redoing: nil))
    }

    /// The one trash code path, used by Move to Trash and by Redo.
    private func startTrash(_ id: NodeID, in tree: FileTree, redoing entry: TrashEntry?) -> Task<Void, Never> {
        let path = tree.path(of: id)
        let isDir = tree.isDirectory(id)
        let name = tree.name(id)
        isBusy = true
        let ops = self.ops
        return Task { [weak self] in
            let outcome = await self?.onQueue { ops.trash(path: path, isDirectory: isDir) } ?? .failed("")
            guard let self else { return }
            defer {
                self.isBusy = false
                self.undoChanged()
            }
            guard self.isCurrent(tree) else { return }
            switch outcome {
            case .trashed(let url):
                await self.finishTrash(id, in: tree, url: url, name: name, path: path, isDirectory: isDir, entry: entry)
            case .missing:
                if let entry { self.drop(entry) }
                await self.detachMissing(below: id, in: tree)
            case .kindChanged(let nowFolder):
                if let entry { self.drop(entry) }
                self.show(ActionWording.kindChanged(name, nowFolder: nowFolder), kind: .failure)
            case .noTrash:
                if let entry { self.drop(entry) }
                self.show(ActionWording.noTrashOnVolume, kind: .failure)
            case .failed(let message):
                if let entry { self.drop(entry) }
                self.show(ActionWording.trashFailed(name, message), kind: .failure)
            }
        }
    }

    /// After a successful trash: detach through the mutation gate (ancestor totals, item
    /// counts, extension stats, hard link owners), move the selection to a neighbor, register
    /// the undo entry, update the chip, and say what did not free space (P1-20, P1-28, P2-10).
    private func finishTrash(_ id: NodeID, in tree: FileTree, url: URL, name: String, path: String, isDirectory: Bool,
                             entry: TrashEntry?) async {
        guard let app, tree.isVisible(id) else { return }
        let neighbor = ActionRules.neighbor(afterTrashing: id, in: tree, sort: app.treeMemory.sort)
        let flags = tree.nodeFlags(id)
        let link = flags.contains(.hardLink) ? tree.hardLinkInfo(id) : nil
        let accounting = TrashAccounting.collect(id, in: tree)
        // Checked again inside the gate: nothing else may have detached it while waiting.
        guard let effect = await tree.mutationGate.mutate(tree, { m in tree.isVisible(id) ? m.detach(id) : nil }) else { return }
        let bytes = accounting.reclaimable(rootDelta: effect.rootDelta, in: tree)

        let e = entry ?? TrashEntry(node: id, name: name, originalPath: path, isDirectory: isDirectory)
        e.trashURL = url
        e.chipBytes = bytes
        e.state = .trashed
        if entry == nil {
            // A new trash clears the redo stack.
            entries.removeAll { $0.state == .restored }
            entries.append(e)
            undoManager.beginUndoGrouping()
            registerUndo(e)
            undoManager.endUndoGrouping()
        }
        trashedBytes &+= bytes
        trashedCount += 1
        lastTrashFolder = url.deletingLastPathComponent()

        if let sel = app.selection.selected, !tree.isVisible(sel) {
            app.selection.select(neighbor, origin: .action)
        }
        app.noteTreeMutated()
        quickLook.selectionChanged()
        if playsSounds { FileActions.playTrashSound() }

        if let link {
            if link.visibleLinks > 1 {
                show(ActionWording.hardLinkRemains, kind: .info)
            } else if link.hasUnseenLinks {
                show(ActionWording.hardLinkOutside, kind: .info)
            }
        } else if flags.contains(.clone) {
            show(ActionWording.cloneNote, kind: .info)
        }
    }

    // MARK: Undo and Redo

    /// Undo (Command-Z) from any pane: "Undo Move to Trash of “name”" (P1-22).
    @discardableResult
    public func undo() -> Task<Void, Never>? {
        syncTree()
        guard mutationRefusal() == nil, undoManager.canUndo else { return nil }
        lastTask = nil
        undoManager.undo()
        undoChanged()
        return lastTask
    }

    /// Redo (Shift-Command-Z): the same code path as Move to Trash.
    @discardableResult
    public func redo() -> Task<Void, Never>? {
        syncTree()
        guard mutationRefusal() == nil, undoManager.canRedo else { return nil }
        lastTask = nil
        undoManager.redo()
        undoChanged()
        return lastTask
    }

    private func registerUndo(_ e: TrashEntry) {
        undoManager.registerUndo(withTarget: e) { [weak self] e in
            MainActor.assumeIsolated { self?.undoEntry(e) }
        }
        undoManager.setActionName(ActionWording.undoActionName(e.name))
    }

    private func registerRedo(_ e: TrashEntry) {
        undoManager.registerUndo(withTarget: e) { [weak self] e in
            MainActor.assumeIsolated { self?.redoEntry(e) }
        }
        undoManager.setActionName(ActionWording.undoActionName(e.name))
    }

    /// Runs inside `undoManager.undo()`: registers the Redo now (registrations made later
    /// would land on the wrong stack) and starts the restore.
    private func undoEntry(_ e: TrashEntry) {
        registerRedo(e)
        lastTask = startRestore(e)
    }

    /// Runs inside `undoManager.redo()`: registers the Undo now and trashes again.
    private func redoEntry(_ e: TrashEntry) {
        registerUndo(e)
        guard let tree, tree.isVisible(e.node) else {
            drop(e)
            return
        }
        lastTask = startTrash(e.node, in: tree, redoing: e)
    }

    /// Moves the item back (never overwriting anything), reattaches the node and selects it.
    /// Failures leave the model untouched, drop the entry and say where the item is (P1-21).
    private func startRestore(_ e: TrashEntry) -> Task<Void, Never>? {
        guard let app, let tree, let trashURL = e.trashURL else { return nil }
        let parent = tree.parent[Int(e.node)]
        guard tree.isTombstoned(e.node), parent != FileTree.noParent, tree.isVisible(parent) else {
            drop(e)
            show(ActionWording.undoNotInTrash(e.name), kind: .failure, button: .showInTrash(trashURL))
            return nil
        }
        isBusy = true
        let ops = self.ops
        let mountPoint = facts.mountPoint
        let folder = tree.name(parent)
        let trashPath = trashURL.path
        return Task { [weak self] in
            let outcome = await self?.onQueue {
                ops.restore(trashPath: trashPath, originalPath: e.originalPath, isDirectory: e.isDirectory,
                            volumeMountPoint: mountPoint)
            } ?? .failed("")
            guard let self else { return }
            defer {
                self.isBusy = false
                self.undoChanged()
            }
            guard self.isCurrent(tree) else { return }
            switch outcome {
            case .restored, .alreadyBack:
                // Re-running the owner rule in reattach returns hard link ownership to where it
                // was, with no saved state (P1-28).
                let ok = await tree.mutationGate.mutate(tree) { m -> Bool in
                    let p = tree.parent[Int(e.node)]
                    guard tree.isTombstoned(e.node), tree.isVisible(p) else { return false }
                    m.reattach(e.node)
                    return true
                }
                guard ok else {
                    self.drop(e)
                    return
                }
                e.state = .restored
                self.trashedBytes = self.trashedBytes >= e.chipBytes ? self.trashedBytes - e.chipBytes : 0
                self.trashedCount = max(0, self.trashedCount - 1)
                app.selection.select(e.node, origin: .action)
                app.noteTreeMutated()
                self.quickLook.selectionChanged()
            case .occupied:
                self.failRestore(e, ActionWording.undoOccupied(e.name, folder: folder), trashURL)
            case .parentGone:
                self.failRestore(e, ActionWording.undoParentGone(e.name, folder: folder), trashURL)
            case .volumeGone:
                self.failRestore(e, ActionWording.undoVolumeGone(e.name), trashURL)
            case .notInTrash:
                self.failRestore(e, ActionWording.undoNotInTrash(e.name), trashURL)
            case .failed(let message):
                self.failRestore(e, ActionWording.undoFailed(e.name, message), trashURL)
            }
        }
    }

    private func failRestore(_ e: TrashEntry, _ text: String, _ trashURL: URL) {
        drop(e)
        show(text, kind: .failure, button: .showInTrash(trashURL))
    }

    /// Removes an entry from both stacks, then every entry that can no longer succeed.
    private func drop(_ e: TrashEntry) {
        undoManager.removeAllActions(withTarget: e)
        entries.removeAll { $0 === e }
        pruneEntries()
        undoChanged()
    }

    /// Drops entries whose node sits below a detached folder that no live entry can bring back
    /// (a folder detached as vanished, or a folder whose own Undo failed, P2-06).
    private func pruneEntries() {
        guard let tree else { return }
        var changed = true
        while changed {
            changed = false
            let restorable = Set(entries.filter { $0.state == .trashed }.map(\.node))
            for e in entries where !TrashEntryRules.isReachable(e.node, in: tree, restorable: restorable) {
                undoManager.removeAllActions(withTarget: e)
                entries.removeAll { $0 === e }
                changed = true
                break
            }
        }
    }

    private func undoChanged() {
        undoRevision &+= 1
    }

    // MARK: Missing items (P1-41, P1-43, P1-49, P2-06)

    /// Checks that `id` still exists. If not, walks up to the topmost missing ancestor and
    /// detaches it with a note (no undo entry), dropping the undo entries below it. If the
    /// scan root itself is gone the action fails with "volume not available" (or "no longer
    /// there" when the volume is still mounted).
    func ensurePresent(_ id: NodeID, in tree: FileTree) async -> Bool {
        let chain = ActionRules.chainPaths(to: id, in: tree)
        let paths = chain.map(\.path)
        let missing = await Task.detached { ActionRules.topmostMissing(paths) }.value
        guard let k = missing else { return true }
        guard isCurrent(tree) else { return false }
        await handleMissing(chain[k].id, in: tree)
        return false
    }

    /// The trash found its item gone: find the topmost missing node at or above `id`.
    private func detachMissing(below id: NodeID, in tree: FileTree) async {
        let chain = ActionRules.chainPaths(to: id, in: tree)
        let paths = chain.map(\.path)
        let missing = await Task.detached { ActionRules.topmostMissing(paths) }.value
        guard isCurrent(tree) else { return }
        await handleMissing(missing.map { chain[$0].id } ?? id, in: tree, holdingBusy: true)
    }

    /// - Parameter holdingBusy: the caller is the operation in flight (a trash that found its
    ///   item gone), so it may mutate.
    private func handleMissing(_ node: NodeID, in tree: FileTree, holdingBusy: Bool = false) async {
        guard let app else { return }
        if node == 0 {
            let mounted = ActionRules.isVolumeMounted(facts.mountPoint) && app.isRootVolumeConnected
            show(mounted ? ActionWording.rootGone : ActionWording.volumeNotAvailable, kind: .failure)
            return
        }
        let name = tree.name(node)
        guard app.state.isLoaded, tree.isVisible(node) else {
            show(ActionWording.goneDuringScan(name), kind: .info)
            return
        }
        // Another operation in flight owns the model until it completes; just say so.
        guard holdingBusy || !isBusy else {
            show(ActionWording.goneDuringScan(name), kind: .info)
            return
        }
        isBusy = true
        let neighbor = ActionRules.neighbor(afterTrashing: node, in: tree, sort: app.treeMemory.sort)
        await tree.mutationGate.mutate(tree) { m in
            if tree.isVisible(node) { m.detach(node) }
        }
        if !holdingBusy { isBusy = false }
        pruneEntries()
        undoChanged()
        if let sel = app.selection.selected, !tree.isVisible(sel) {
            app.selection.select(neighbor, origin: .action)
        }
        app.noteTreeMutated()
        quickLook.selectionChanged()
        show(ActionWording.gone(name), kind: .info)
    }

    // MARK: Notices

    func show(_ text: String, kind: ActionNotice.Kind, button: ActionNotice.Button? = nil) {
        noticeSerial += 1
        let n = ActionNotice(id: noticeSerial, text: text, kind: kind, button: button)
        notice = n
        noticeClear?.cancel()
        let seconds: Double = kind == .failure ? 10 : 5
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.notice?.id == n.id else { return }
            self.notice = nil
        }
    }

    public func dismissNotice() {
        noticeClear?.cancel()
        notice = nil
    }

    /// The notice's button.
    public func run(_ button: ActionNotice.Button) {
        switch button {
        case .showInTrash(let url):
            if ActionRules.exists(url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url.deletingLastPathComponent())
            }
        }
        dismissNotice()
    }

    /// Open Trash on the chip: the Trash of the last trashed item's volume (P2-15).
    public func openTrash() {
        let folder = lastTrashFolder ?? FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
        if let folder { NSWorkspace.shared.open(folder) }
    }

    // MARK: Helpers

    private func isCurrent(_ tree: FileTree) -> Bool {
        app?.tree === tree && self.tree === tree
    }

    private func track(_ task: Task<Void, Never>?) -> Task<Void, Never>? {
        if let task { lastTask = task }
        return task
    }

    /// Runs `body` on the serial operations queue.
    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            queue.async { c.resume(returning: body()) }
        }
    }

    static func playTrashSound() {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif"
        let enabled = UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool ?? true
        guard enabled else { return }
        NSSound(contentsOfFile: path, byReference: true)?.play()
    }
}

/// Which undo entries can still succeed (P2-06).
enum TrashEntryRules {
    /// True when every detached folder above `node` is one a live entry can bring back first.
    static func isReachable(_ node: NodeID, in tree: FileTree, restorable: Set<NodeID>) -> Bool {
        guard Int(node) < tree.count else { return false }
        var cur = tree.parent[Int(node)]
        while cur != FileTree.noParent {
            if tree.isTombstoned(cur) && !restorable.contains(cur) { return false }
            cur = tree.parent[Int(cur)]
        }
        return true
    }
}

// MARK: AppState hookup

/// One `FileActions` per `AppState`, created on first use (`AppState.swift` is single-writer,
/// so the controller lives here rather than as a stored property).
@MainActor
private enum FileActionsRegistry {
    static var byApp: [ObjectIdentifier: FileActions] = [:]
}

@MainActor
extension AppState {
    /// The action layer for this app state.
    public var actions: FileActions {
        let key = ObjectIdentifier(self)
        if let a = FileActionsRegistry.byApp[key], a.app === self { return a }
        let a = FileActions(app: self)
        FileActionsRegistry.byApp[key] = a
        return a
    }

    /// Installs a controller with injected disk operations (tests).
    func installActions(ops: FileOperating) -> FileActions {
        let a = FileActions(app: self, ops: ops)
        FileActionsRegistry.byApp[ObjectIdentifier(self)] = a
        return a
    }
}
