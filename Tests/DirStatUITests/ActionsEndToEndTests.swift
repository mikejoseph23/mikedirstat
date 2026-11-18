import AppKit
import Darwin
import DirStatCore
import XCTest
@testable import DirStatUI

/// Milestone 14: end-to-end correctness of the file actions against real scans of a temporary
/// folder and the real Trash (P1-20, P1-21, P1-22, P1-28, P1-29, P1-49, P2-05, P2-06, P2-15).
///
/// The strongest check used throughout: after every trash, undo and redo, the incrementally
/// maintained model equals the model of a brand new scan of what is on disk, and an undo
/// restores the exact prior disk state (same inodes) and the exact prior model.
@MainActor
final class ActionsEndToEndTests: ActionsTestBase {
    private func inode(_ path: String) -> UInt64? {
        var st = stat()
        return lstat(path, &st) == 0 ? UInt64(st.st_ino) : nil
    }

    // MARK: Trash, undo, redo of each kind of item (P1-20, P1-22, P1-28)

    /// Trash `rel`, check disk and model against a fresh scan, undo (exact prior state), redo,
    /// undo again.
    private func roundTrip(_ rel: String, freesBytes: Bool, extFilesLost: [String: UInt64]? = nil,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let id = node(app, rel)
        let isDir = tree.isDirectory(id)
        let before = ModelState(tree)
        let disk0 = diskState()
        XCTAssertEqual(before, freshModelState(), "the starting model equals a scan", file: file, line: line)
        let nodeSize = tree.size[Int(id)]
        let removedItems: UInt32 = isDir ? tree.itemCount[Int(id)] + 1 : 1
        let ancestors = (tree.path(from: 0, to: id) ?? []).dropLast().map { tree.path(of: $0) }
        let prefix = tagged(rel)

        app.selection.select(id, origin: .tree)
        await a.moveToTrash(event: nil)?.value

        // On disk: gone from its folder, in the Trash, same inodes.
        XCTAssertFalse(exists(rel), "gone from its folder", file: file, line: line)
        let inTrash = try XCTUnwrap(trashPath(a, rel), file: file, line: line)
        XCTAssertTrue(inTrash.hasPrefix(NSHomeDirectory() + "/.Trash/"), inTrash, file: file, line: line)
        XCTAssertEqual(inode(inTrash), disk0[prefix]?.inode, "the same item is in the Trash", file: file, line: line)
        for (sub, entry) in diskState(of: inTrash) {
            XCTAssertEqual(entry, disk0[prefix + "/" + sub], "\(sub) moved intact", file: file, line: line)
        }
        let disk1 = diskState()
        XCTAssertEqual(disk1.keys.filter { $0 == prefix || $0.hasPrefix(prefix + "/") }.count, 0, file: file, line: line)

        // Model: totals, item counts, extension stats, ownership; equal to a fresh scan.
        let trashed = ModelState(tree)
        let freed = freesBytes ? nodeSize : 0
        XCTAssertTrue(tree.isTombstoned(id), file: file, line: line)
        XCTAssertEqual(trashed.rootSize, before.rootSize - freed, "total", file: file, line: line)
        XCTAssertEqual(trashed.rootItems, before.rootItems - removedItems, "item count", file: file, line: line)
        if freesBytes {
            for path in ancestors {
                XCTAssertEqual(trashed.nodes[path]!.size, before.nodes[path]!.size - freed, "size of \(path)", file: file, line: line)
                XCTAssertEqual(trashed.nodes[path]!.items, before.nodes[path]!.items - removedItems, "items of \(path)", file: file, line: line)
            }
        }
        if let lost = extFilesLost {
            for (ext, n) in lost {
                XCTAssertEqual(trashed.extFiles[ext] ?? 0, (before.extFiles[ext] ?? 0) - n, "files with extension \(ext)", file: file, line: line)
            }
        }
        XCTAssertEqual(trashed, freshModelState(), "incremental model equals a fresh scan", file: file, line: line)
        XCTAssertEqual(a.chipBytes, freed, "chip", file: file, line: line)
        XCTAssertTrue(a.showsChip, file: file, line: line)
        XCTAssertEqual(a.trashedCount, 1, file: file, line: line)
        XCTAssertFalse(a.isBusy, file: file, line: line)

        // Undo: the exact prior state on disk and in the model.
        await a.undo()?.value
        XCTAssertNil(trashFailureNotice(a), file: file, line: line)
        XCTAssertEqual(diskState(), disk0, "exact prior state on disk, same inodes", file: file, line: line)
        XCTAssertFalse(ActionRules.exists(inTrash), "no longer in the Trash", file: file, line: line)
        XCTAssertEqual(ModelState(tree), before, "exact prior model", file: file, line: line)
        XCTAssertEqual(tree.tombstoneCount, 0, file: file, line: line)
        XCTAssertEqual(a.chipBytes, 0, file: file, line: line)
        XCTAssertFalse(a.showsChip, file: file, line: line)
        XCTAssertEqual(app.selection.selected, id, "the restored item is selected", file: file, line: line)

        // Redo: the same as the first trash.
        await a.redo()?.value
        XCTAssertEqual(ModelState(tree), trashed, "redo repeats the trash", file: file, line: line)
        XCTAssertEqual(diskState(), disk1, file: file, line: line)
        XCTAssertTrue(ActionRules.exists(try XCTUnwrap(trashPath(a, rel), file: file, line: line)), "back in the Trash", file: file, line: line)
        XCTAssertEqual(a.chipBytes, freed, "redo adds again", file: file, line: line)
        XCTAssertEqual(a.trashedCount, 1, file: file, line: line)

        await a.undo()?.value
        XCTAssertEqual(ModelState(tree), before, file: file, line: line)
        XCTAssertEqual(diskState(), disk0, file: file, line: line)
        XCTAssertEqual(a.chipBytes, 0, file: file, line: line)
    }

    private func trashFailureNotice(_ a: FileActions) -> ActionNotice? {
        a.notice?.kind == .failure ? a.notice : nil
    }

    func testTrashUndoRedoOfAFile() async throws {
        try await roundTrip("mid/b.jpg", freesBytes: true, extFilesLost: ["jpg": 1])
    }

    func testTrashUndoRedoOfAFolder() async throws {
        try await roundTrip("big", freesBytes: true, extFilesLost: ["png": 1, "txt": 1])
    }

    func testTrashUndoRedoOfAHardLinkOwner() async throws {
        XCTAssertEqual(link(p("x.txt"), p("y.txt")), 0)
        try await roundTrip("x.txt", freesBytes: false)
    }

    func testTrashUndoRedoOfANonOwnerHardLink() async throws {
        XCTAssertEqual(link(p("x.txt"), p("y.txt")), 0)
        try await roundTrip("y.txt", freesBytes: false)
    }

    /// Owner and non-owner: who owns the bytes before, after the trash, and after the undo.
    func testHardLinkOwnershipFollowsTheTrashAndTheUndo() async throws {
        XCTAssertEqual(link(p("x.txt"), p("y.txt")), 0)
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let x = node(app, "x.txt"), y = node(app, "y.txt")
        let allocated = tree.hardLinkInfo(x)!.allocated
        XCTAssertGreaterThan(allocated, 0)
        XCTAssertEqual(tree.hardLinkInfo(x)?.isOwner, true)
        XCTAssertEqual(tree.size[Int(x)], allocated)
        XCTAssertEqual(tree.size[Int(y)], 0)

        // Trash the non-owner: nothing moves.
        await a.moveToTrash(y, event: nil)?.value
        XCTAssertEqual(tree.hardLinkInfo(x)?.isOwner, true)
        XCTAssertEqual(tree.size[Int(x)], allocated)
        XCTAssertEqual(a.notice?.text, ActionWording.hardLinkRemains)
        await a.undo()?.value
        XCTAssertEqual(tree.size[Int(y)], 0)
        XCTAssertEqual(tree.hardLinkInfo(y)?.isOwner, false)

        // Trash the owner: the surviving link takes over the bytes.
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertEqual(tree.hardLinkInfo(y)?.isOwner, true)
        XCTAssertEqual(tree.size[Int(y)], allocated)
        XCTAssertEqual(tree.size[0], ModelState(tree).rootSize)
        await a.undo()?.value
        XCTAssertEqual(tree.hardLinkInfo(x)?.isOwner, true, "ownership returns")
        XCTAssertEqual(tree.size[Int(x)], allocated)
        XCTAssertEqual(tree.size[Int(y)], 0)
    }

    // MARK: Undo failure paths (P1-21, P2-05)

    /// Trashes `rel`, lets `spoil` change the disk, runs Undo and checks the model stayed as it
    /// was after the trash, the entry is gone, and the notice names where the item is.
    private func undoFailure(_ rel: String, spoil: (String) throws -> Void, expect: (String) -> String,
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let id = node(app, rel)
        await a.moveToTrash(id, event: nil)?.value
        let inTrash = try XCTUnwrap(trashPath(a, rel), file: file, line: line)
        let trashed = ModelState(tree)
        let chip = a.chipBytes
        try spoil(inTrash)
        await a.undo()?.value
        XCTAssertEqual(ModelState(tree), trashed, "model untouched", file: file, line: line)
        XCTAssertTrue(tree.isTombstoned(id), file: file, line: line)
        XCTAssertFalse(a.isEnabled(.undo), "the entry is dropped", file: file, line: line)
        XCTAssertFalse(a.isEnabled(.redo), "from both stacks", file: file, line: line)
        XCTAssertEqual(a.notice?.kind, .failure, file: file, line: line)
        XCTAssertEqual(a.notice?.text, expect(tagged(rel)), file: file, line: line)
        XCTAssertEqual(a.chipBytes, chip, "still in the Trash, still counted", file: file, line: line)
        XCTAssertFalse(a.isBusy, file: file, line: line)
        if case .showInTrash(let url)? = a.notice?.button {
            XCTAssertEqual(url.path, inTrash, file: file, line: line)
        } else {
            XCTFail("a Show in Trash button", file: file, line: line)
        }
    }

    func testUndoNeverOverwritesAFileAtTheOriginalPath() async throws {
        try await undoFailure("x.txt", spoil: { _ in
            FileManager.default.createFile(atPath: self.p("x.txt"), contents: Data("new".utf8))
        }, expect: { ActionWording.undoOccupied(($0 as NSString).lastPathComponent, folder: (self.root as NSString).lastPathComponent) })
        XCTAssertEqual(try String(contentsOfFile: p("x.txt"), encoding: .utf8), "new")
        let t = NSHomeDirectory() + "/.Trash/" + (tagged("x.txt") as NSString).lastPathComponent
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: t)).count, 100, "the trashed original is untouched")
    }

    func testUndoNeverMergesIntoAFolderAtTheOriginalPath() async throws {
        try await undoFailure("mid", spoil: { _ in
            try FileManager.default.createDirectory(atPath: self.p("mid"), withIntermediateDirectories: false)
            FileManager.default.createFile(atPath: self.p("mid/other.txt"), contents: Data("o".utf8))
        }, expect: { ActionWording.undoOccupied(($0 as NSString).lastPathComponent, folder: (self.root as NSString).lastPathComponent) })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p("mid")), [(tagged("mid/other.txt") as NSString).lastPathComponent],
                       "nothing merged or replaced")
    }

    func testUndoWhenTheOriginalFolderIsGone() async throws {
        try await undoFailure("mid/b.jpg", spoil: { _ in
            try FileManager.default.removeItem(atPath: self.p("mid"))
        }, expect: { ActionWording.undoParentGone(($0 as NSString).lastPathComponent, folder: (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent) })
        XCTAssertFalse(exists("mid"), "the folder was not recreated")
    }

    func testUndoWhenTheItemWasRemovedFromTheTrash() async throws {
        try await undoFailure("mid", spoil: { inTrash in
            try FileManager.default.removeItem(atPath: inTrash)
        }, expect: { ActionWording.undoNotInTrash(($0 as NSString).lastPathComponent) })
        XCTAssertFalse(exists("mid"))
    }

    /// Finder's Put Back (or a drag out of the Trash) already returned the item: Undo only
    /// reattaches it, with no error.
    private func putBackThenUndo(_ rel: String) async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let before = ModelState(tree)
        let disk0 = diskState()
        let id = node(app, rel)
        await a.moveToTrash(id, event: nil)?.value
        try FileManager.default.moveItem(atPath: try XCTUnwrap(trashPath(a, rel)), toPath: p(rel))
        await a.undo()?.value
        XCTAssertNil(a.notice, "no error")
        XCTAssertEqual(ModelState(tree), before)
        XCTAssertEqual(diskState(), disk0)
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertEqual(app.selection.selected, id)
        XCTAssertTrue(a.isEnabled(.redo), "redo is offered")
    }

    func testUndoAfterThePutBackOfAFileReattachesWithoutError() async throws {
        try await putBackThenUndo("x.txt")
    }

    func testUndoAfterThePutBackOfAFolderReattachesWithoutError() async throws {
        try await putBackThenUndo("big")
    }

    /// A folder's Undo that fails also drops the Undo of the file trashed from inside it
    /// first: it could never succeed (P2-06).
    func testFailedUndoOfAFolderDropsTheEntriesBelowIt() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        await a.moveToTrash(node(app, "big/inner/deep.png"), event: nil)?.value
        await a.moveToTrash(node(app, "big"), event: nil)?.value
        let trashed = ModelState(tree)
        try FileManager.default.createDirectory(atPath: p("big"), withIntermediateDirectories: false)
        await a.undo()?.value
        XCTAssertEqual(a.notice?.kind, .failure)
        XCTAssertEqual(ModelState(tree), trashed)
        XCTAssertFalse(a.isEnabled(.undo), "the file's entry went with the folder's")
        XCTAssertFalse(a.isEnabled(.redo))
    }

    // MARK: Nested undo (P2-06)

    func testNestedUndoAndRedoRunInOrderAndRestoreEverythingExactly() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let before = ModelState(tree)
        let disk0 = diskState()
        let deep = node(app, "big/inner/deep.png"), big = node(app, "big")

        await a.moveToTrash(deep, event: nil)?.value
        let afterFile = ModelState(tree)
        await a.moveToTrash(big, event: nil)?.value
        let afterBoth = ModelState(tree)
        XCTAssertEqual(afterBoth, freshModelState())

        await a.undo()?.value
        XCTAssertEqual(ModelState(tree), afterFile, "the folder first, without the file trashed earlier")
        XCTAssertFalse(exists("big/inner/deep.png"))
        await a.undo()?.value
        XCTAssertEqual(ModelState(tree), before)
        XCTAssertEqual(diskState(), disk0)
        XCTAssertFalse(a.isEnabled(.undo))

        await a.redo()?.value
        XCTAssertEqual(ModelState(tree), afterFile, "redo goes in the same order")
        await a.redo()?.value
        XCTAssertEqual(ModelState(tree), afterBoth)
        XCTAssertFalse(exists("big"))
        XCTAssertFalse(a.isEnabled(.redo))
    }

    /// Trashing, then the folder vanishing outside the app: the file's undo entry goes with it.
    func testADetachedVanishedAncestorDropsTheUndoEntriesOfItsDescendants() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        await a.moveToTrash(node(app, "big/inner/deep.png"), event: nil)?.value
        await a.moveToTrash(node(app, "mid/b.jpg"), event: nil)?.value
        XCTAssertTrue(a.isEnabled(.undo))
        try FileManager.default.removeItem(atPath: p("big"))
        let big = node(app, "big"), a_txt = node(app, "big/a.txt")
        await a.moveToTrash(a_txt, event: nil)?.value
        XCTAssertTrue(tree.isTombstoned(big))
        XCTAssertEqual(tree.tombstoneCount, 3, "deep.png, b.jpg and big itself")
        // Only the entry outside the vanished folder is left.
        XCTAssertEqual(a.undoTitle, "Undo Move to Trash of “\(tagged("b.jpg"))”")
        await a.undo()?.value
        XCTAssertTrue(exists("mid/b.jpg"))
        XCTAssertFalse(a.isEnabled(.undo), "the entry of deep.png is gone")
    }

    // MARK: Failure paths (P1-29, P1-49)

    func testReadOnlyLocationFailsWithTheSystemMessageAndChangesNothing() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let b = node(app, "mid/b.jpg")
        let before = ModelState(tree)
        XCTAssertEqual(chmod(p("mid"), 0o555), 0)
        app.selection.select(b, origin: .tree)
        XCTAssertTrue(a.availability(.moveToTrash).isEnabled, "the volume is writable; the folder is the problem")
        await a.moveToTrash(event: nil)?.value
        XCTAssertTrue(exists("mid/b.jpg"), "not moved")
        XCTAssertFalse(tree.isTombstoned(b))
        XCTAssertEqual(ModelState(tree), before)
        XCTAssertEqual(a.notice?.kind, .failure)
        XCTAssertTrue(a.notice?.text.hasPrefix("“\(tagged("b.jpg"))” could not be moved to the Trash.") == true, a.notice?.text ?? "")
        XCTAssertFalse(a.isEnabled(.undo))
        XCTAssertEqual(a.trashedCount, 0)
        XCTAssertFalse(a.showsChip)
        XCTAssertFalse(a.isBusy)
        XCTAssertTrue(a.isEnabled(.moveToTrash), "still available for another item")
    }

    func testItemDeletedExternallyBeforeTheTrashDetachesTheTopmostMissingAncestorOnce() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let big = node(app, "big"), deep = node(app, "big/inner/deep.png"), aTxt = node(app, "big/a.txt")
        let total = tree.size[0], bigSize = tree.size[Int(big)]
        try FileManager.default.removeItem(atPath: p("big"))

        app.selection.select(deep, origin: .tree)
        await a.moveToTrash(event: nil)?.value
        XCTAssertTrue(tree.isTombstoned(big), "the topmost missing ancestor")
        XCTAssertFalse(tree.isTombstoned(deep), "once, not each node below it")
        XCTAssertFalse(tree.isTombstoned(aTxt))
        XCTAssertEqual(tree.tombstoneCount, 1)
        XCTAssertEqual(tree.size[0], total - bigSize)
        XCTAssertEqual(ModelState(tree), freshModelState())
        XCTAssertEqual(a.notice?.text, ActionWording.gone(tagged("big")))
        XCTAssertFalse(a.isEnabled(.undo), "no undo entry")
        XCTAssertEqual(a.trashedCount, 0)
        XCTAssertFalse(a.showsChip)
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertNil(a.moveToTrash(aTxt, event: nil), "an item below a detached folder is not actionable")
        XCTAssertEqual(tree.tombstoneCount, 1)
    }

    func testItemDeletedExternallyIsDetachedWhenItIsTheMissingOne() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let x = node(app, "x.txt")
        try FileManager.default.removeItem(atPath: p("x.txt"))
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertTrue(tree.isTombstoned(x))
        XCTAssertEqual(a.notice?.text, ActionWording.gone(tagged("x.txt")))
        XCTAssertFalse(a.isEnabled(.undo))
        XCTAssertEqual(ModelState(tree), freshModelState())
    }

    func testAFolderThatBecameAFileIsNotTrashedEither() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let mid = node(app, "mid")
        let before = ModelState(tree)
        try FileManager.default.removeItem(atPath: p("mid"))
        FileManager.default.createFile(atPath: p("mid"), contents: Data("now a file".utf8))
        await a.moveToTrash(mid, event: nil)?.value
        XCTAssertTrue(exists("mid"))
        XCTAssertFalse(tree.isTombstoned(mid))
        XCTAssertEqual(ModelState(tree), before)
        XCTAssertEqual(a.notice?.text, ActionWording.kindChanged(tagged("mid"), nowFolder: false))
        XCTAssertFalse(a.isEnabled(.undo))
    }

    // MARK: Menu validation (P1-05, P1-24, P1-29, P1-47, P2-06)

    private func enabledActions(_ a: FileActions) -> Set<FileAction> {
        Set(FileAction.allCases.filter { a.isEnabled($0) })
    }

    private let readOnlyActions: Set<FileAction> = [.revealInFinder, .quickLook, .copyPath]

    /// Every action across every scan state. Rows: what is enabled with an item selected.
    func testEveryActionAcrossEveryScanState() async throws {
        // No scan yet.
        let idle = makeApp()
        XCTAssertEqual(enabledActions(idle.actions), [], "nothing to act on")

        // Scanning and finalizing: the read-only actions only.
        let app = makeApp()
        XCTAssertTrue(app.startScan(path: root))
        let a = app.actions
        app.selection.select(0, origin: .tree)
        XCTAssertTrue(app.state.isScanning)
        XCTAssertEqual(enabledActions(a), readOnlyActions, "scanning")
        while app.state.isScanning {
            app.tick()
            usleep(1_000)
        }
        XCTAssertTrue(app.state.isFinalizing)
        XCTAssertEqual(enabledActions(a), readOnlyActions, "finalizing")

        // Loaded: a folder selected, nothing to undo yet.
        app.finalizeNow()
        XCTAssertEqual(app.state, .loaded(.complete))
        let mid = node(app, "mid")
        app.selection.select(mid, origin: .tree)
        XCTAssertEqual(enabledActions(a), readOnlyActions.union([.moveToTrash, .zoomIn, .zoomToFolder]), "loaded")

        // After a trash: Undo; after an undo: Redo.
        await a.moveToTrash(node(app, "x.txt"), event: nil)?.value
        XCTAssertEqual(enabledActions(a), readOnlyActions.union([.moveToTrash, .undo, .zoomIn, .zoomToFolder]), "loaded, undo available")
        await a.undo()?.value
        app.selection.select(mid, origin: .tree)
        XCTAssertEqual(enabledActions(a), readOnlyActions.union([.moveToTrash, .redo, .zoomIn, .zoomToFolder]), "loaded, redo available")

        // Zoomed in: Zoom Out and Reset Zoom join.
        XCTAssertTrue(app.zoomTreemap(to: mid, origin: .command))
        XCTAssertTrue(a.isEnabled(.zoomOut))
        XCTAssertTrue(a.isEnabled(.resetZoom))
        XCTAssertFalse(a.isEnabled(.zoomIn), "already zoomed to the selected folder")

        // The New Scan overlay turns everything off.
        app.showNewScan()
        XCTAssertEqual(enabledActions(a), [], "overlay")
        app.dismissNewScan()
        XCTAssertFalse(enabledActions(a).isEmpty)
    }

    func testEveryActionInAPartialResult() {
        let blocked = tagged("big")
        let app = makeApp(hook: { rel in
            if rel == blocked { usleep(400_000) }
            return 0
        })
        XCTAssertTrue(app.startScan(path: root))
        let deadline = Date().addingTimeInterval(5)
        while app.tree?.directoryState(0) == .pending && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.stop()
        app.finalizeNow()
        XCTAssertEqual(app.state, .loaded(.partial(.stopped)))
        let a = app.actions
        app.selection.select(node(app, "x.txt"), origin: .tree)
        XCTAssertTrue(a.isEnabled(.moveToTrash), "partial results allow Trash")
        XCTAssertTrue(a.isEnabled(.revealInFinder))
        XCTAssertTrue(a.isEnabled(.quickLook))
        XCTAssertTrue(a.isEnabled(.copyPath))
        XCTAssertFalse(a.isEnabled(.undo), "nothing to undo yet")
        XCTAssertFalse(a.isEnabled(.redo))
    }

    func testEveryActionWhileAnOperationIsInFlight() async {
        let app = makeApp()
        let ops = ScriptedOperations()
        let a = app.installActions(ops: ops)
        scanToLoaded(app)
        await a.moveToTrash(node(app, "mid/b.jpg"), event: nil)?.value
        ops.holds = true
        app.selection.select(node(app, "big"), origin: .tree)
        let task = a.moveToTrash(event: nil)
        XCTAssertTrue(a.isBusy)
        XCTAssertEqual(enabledActions(a), readOnlyActions.union([.zoomIn, .zoomToFolder]),
                       "trash, undo and redo wait; reading and zooming do not")
        ops.holds = false
        ops.gate.signal()
        await task?.value
        XCTAssertTrue(a.isEnabled(.undo))
        XCTAssertTrue(a.isEnabled(.moveToTrash))
    }

    /// Node kinds that a real scan produces: file, folder, scan root, symlink, package, inside
    /// a Trash folder, inaccessible folder.
    func testMoveToTrashAcrossRealNodeKinds() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/Thing.app/Contents", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/Thing.app/Contents/bin", contents: Data(count: 5_000))
        try fm.createDirectory(atPath: root + "/.Trash", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/.Trash/old.zip", contents: Data(count: 5_000))
        try fm.createSymbolicLink(atPath: p("ln"), withDestinationPath: p("mid"))
        try fm.createDirectory(atPath: root + "/locked", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/locked/secret", contents: Data(count: 5_000))
        XCTAssertEqual(chmod(root + "/locked", 0o000), 0)

        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        a.syncTree()
        let tree = app.tree!
        func at(_ abs: String) -> NodeID { tree.node(atPath: abs)! }

        // (node, Trash reason or nil when allowed)
        let rows: [(String, NodeID, String?)] = [
            ("file", node(app, "x.txt"), nil),
            ("folder", node(app, "big"), nil),
            ("file in a folder", node(app, "big/inner/deep.png"), nil),
            ("scan root", 0, ActionRules.rootReason),
            ("symlink", node(app, "ln"), nil),
            ("package", at(root + "/Thing.app"), nil),
            ("inside a package", at(root + "/Thing.app/Contents/bin"), nil),
            ("Trash folder", at(root + "/.Trash"), ActionRules.inTrashReason),
            ("item in a Trash folder", at(root + "/.Trash/old.zip"), ActionRules.inTrashReason),
            ("inaccessible folder", at(root + "/locked"), ActionRules.inaccessibleReason),
        ]
        XCTAssertTrue(tree.nodeFlags(at(root + "/Thing.app")).contains(.package))
        XCTAssertTrue(tree.nodeFlags(node(app, "ln")).contains(.symlink))
        XCTAssertTrue(tree.nodeFlags(at(root + "/locked")).contains(.inaccessible))
        for (label, id, reason) in rows {
            app.selection.select(id, origin: .tree)
            let trash = a.availability(.moveToTrash)
            XCTAssertEqual(trash.isEnabled, reason == nil, label)
            XCTAssertEqual(trash.reason, reason, label)
            for action in [FileAction.revealInFinder, .quickLook, .copyPath] {
                XCTAssertTrue(a.isEnabled(action), "\(action) for \(label)")
            }
        }
        // The context menu says the same, with the reason as its tooltip.
        app.selection.select(at(root + "/locked"), origin: .tree)
        let menu = FileActionMenu(app: app, place: .tree)
        let m = menu.makeMenu()
        menu.menuNeedsUpdate(m)
        let trashItem = try XCTUnwrap(m.items.last)
        XCTAssertFalse(trashItem.isEnabled)
        XCTAssertEqual(trashItem.toolTip, ActionRules.inaccessibleReason)
    }

    /// Kinds a test cannot create on disk (cloud-only items, a read-only volume) on synthetic
    /// trees, through the same availability code the menus use.
    func testMoveToTrashAndQuickLookForCloudOnlyIncompleteAndReadOnlyNodes() {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        a.syncTree()

        func tree(root path: String) -> (FileTree, [String: NodeID]) {
            let t = FileTree(rootPath: path, rootName: "scan", capacity: 64)
            var ids: [String: NodeID] = [:]
            func add(_ name: String, dir: Bool, flags: NodeFlags = []) {
                ids[name] = t.appendChild(name: Array(name.utf8), isDirectory: dir, size: 10, ext: 0, mtime: 0, flags: flags)
            }
            t.beginChildren(of: 0)
            add("plain.txt", dir: false)
            add("cloud.txt", dir: false, flags: .dataless)
            add("cloudDir", dir: true, flags: .dataless)
            add("vol", dir: true, flags: .mountPoint)
            add("partial", dir: true, flags: .incomplete)
            add("mixed", dir: true)
            t.endChildren()
            for name in ["cloudDir", "vol", "partial"] {
                t.beginChildren(of: ids[name]!)
                t.endChildren()
            }
            t.beginChildren(of: ids["mixed"]!)
            add("c.txt", dir: false, flags: .dataless)
            t.endChildren()
            t.rollUp()
            return (t, ids)
        }

        let (t, ids) = tree(root: "/Users/nobody/scan")
        func trash(_ name: String) -> ActionAvailability { a.trashAvailability(ids[name]!, in: t) }
        XCTAssertTrue(trash("plain.txt").isEnabled)
        XCTAssertEqual(trash("cloud.txt").reason, ActionRules.datalessFileReason, "dataless file")
        XCTAssertEqual(trash("cloudDir").reason, ActionRules.cloudFolderReason, "cloud-only folder")
        XCTAssertEqual(trash("vol").reason, ActionRules.mountPointReason, "mount point")
        XCTAssertTrue(trash("partial").isEnabled, "an incomplete folder may be trashed")
        XCTAssertTrue(trash("mixed").isEnabled, "a folder holding cloud-only items may be trashed")
        // Quick Look: the dataless items would be downloaded.
        for name in ["cloud.txt", "cloudDir"] {
            XCTAssertEqual(ActionRules.quickLookRefusal(ids[name]!, in: t), ActionRules.quickLookDatalessReason, name)
        }
        for name in ["plain.txt", "vol", "partial", "mixed"] {
            XCTAssertNil(ActionRules.quickLookRefusal(ids[name]!, in: t), name)
        }

        // The sealed system volume is mounted read-only.
        let (ro, roIDs) = tree(root: "/System/Library")
        XCTAssertEqual(a.trashAvailability(roIDs["plain.txt"]!, in: ro).reason, ActionRules.readOnlyReason, "read-only volume")
        XCTAssertEqual(a.trashAvailability(roIDs["partial"]!, in: ro).reason, ActionRules.readOnlyReason)
    }

    // MARK: Key repeat (P1-26)

    func testAHeldCommandDeleteTrashesOneItemOnly() throws {
        let app = makeApp()
        scanToLoaded(app)
        app.selection.select(node(app, "x.txt"), origin: .tree)
        func key(repeating: Bool) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                characters: "\u{8}", charactersIgnoringModifiers: "\u{8}", isARepeat: repeating, keyCode: 51))
        }
        let a = app.actions
        for _ in 0 ..< 5 {
            XCTAssertNil(a.moveToTrash(event: try key(repeating: true)), "an auto-repeat event does nothing")
        }
        XCTAssertTrue(exists("x.txt"))
        XCTAssertEqual(a.trashedCount, 0)
        XCTAssertNotNil(a.moveToTrash(event: try key(repeating: false)), "the first press does")
    }

    func testAHeldCommandDeleteAfterTheFirstPressDoesNotTrashTheNextItem() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        app.selection.select(node(app, "mid"), origin: .tree)
        let press = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{8}", charactersIgnoringModifiers: "\u{8}", isARepeat: false, keyCode: 51))
        let held = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{8}", charactersIgnoringModifiers: "\u{8}", isARepeat: true, keyCode: 51))
        let task = a.moveToTrash(event: press)
        // Repeats arrive while the first trash is running and after it completed (the selection
        // has moved to the next item by then).
        XCTAssertNil(a.moveToTrash(event: held))
        await task?.value
        XCTAssertNil(a.moveToTrash(event: held))
        XCTAssertNil(a.moveToTrash(event: held))
        XCTAssertEqual(a.trashedCount, 1, "only one item")
        XCTAssertTrue(exists("big/a.txt") && exists("x.txt"))
    }

    // MARK: Chip accounting (P2-15)

    func testChipAddsOnTrashAndRedoSubtractsOnUndoAndResetsOnNewScan() async {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let b = node(app, "mid/b.jpg"), x = node(app, "x.txt")
        let bSize = tree.size[Int(b)], xSize = tree.size[Int(x)]
        XCTAssertGreaterThan(bSize, 0)
        XCTAssertGreaterThan(xSize, 0)
        XCTAssertFalse(a.showsChip)

        await a.moveToTrash(b, event: nil)?.value
        XCTAssertEqual(a.chipBytes, bSize)
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertEqual(a.chipBytes, bSize + xSize)
        XCTAssertEqual(a.trashedCount, 2)
        await a.undo()?.value
        XCTAssertEqual(a.chipBytes, bSize, "undo subtracts what that trash added")
        await a.redo()?.value
        XCTAssertEqual(a.chipBytes, bSize + xSize, "redo adds it again")
        await a.undo()?.value
        await a.undo()?.value
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertFalse(a.showsChip)

        // New Scan (of another folder) starts from zero and clears the undo stack.
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertEqual(a.chipBytes, xSize)
        scanToLoaded(app, path: p("big"))
        a.syncTree()
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertFalse(a.showsChip)
        XCTAssertFalse(a.isEnabled(.undo), "the stack belongs to the old tree")
        XCTAssertFalse(exists("x.txt"), "the item stays in the Trash")
    }

    func testItemsThatFreeNothingAddZero() async throws {
        XCTAssertEqual(link(p("x.txt"), p("y.txt")), 0)
        let outside = root + "-outside-\(token)"
        defer { unlink(outside) }
        XCTAssertEqual(link(p("mid/b.jpg"), outside), 0)
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        // A link whose twin survives in the scan, and the only link seen of a file that has
        // another link outside the scan.
        await a.moveToTrash(node(app, "x.txt"), event: nil)?.value
        XCTAssertEqual(a.chipBytes, 0)
        await a.moveToTrash(node(app, "mid/b.jpg"), event: nil)?.value
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertEqual(a.trashedCount, 2)
        XCTAssertTrue(a.showsChip, "the chip shows, with zero bytes")
        // A plain file adds its size.
        let deep = node(app, "big/inner/deep.png")
        let size = app.tree!.size[Int(deep)]
        await a.moveToTrash(deep, event: nil)?.value
        XCTAssertEqual(a.chipBytes, size)
    }

    // MARK: Zoom and trash (P1-17)

    func testTrashingInsideTheZoomKeepsItAndAnEmptiedZoomRootStaysUntilUndo() async {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let mid = node(app, "mid"), b = node(app, "mid/b.jpg")
        XCTAssertTrue(app.zoomTreemap(to: mid, origin: .command))
        app.selection.select(b, origin: .tree)
        await a.moveToTrash(event: nil)?.value
        XCTAssertEqual(app.selection.zoomRoot, mid, "trashing inside the zoom keeps it")
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: mid, in: tree), .emptyFolder(tagged("mid")),
                       "an emptied zoom root stays and says so")
        XCTAssertTrue(a.isEnabled(.zoomOut), "Zoom Out leaves it")
        await a.undo()?.value
        XCTAssertEqual(app.selection.zoomRoot, mid)
        XCTAssertNotEqual(TreemapEmptyState.state(zoomRoot: mid, in: tree), .emptyFolder(tagged("mid")))
        XCTAssertEqual(app.selection.selected, b)
    }

    func testTrashingTheZoomRootWidensToItsParentAndUndoComesBack() async {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let big = node(app, "big"), inner = node(app, "big/inner")
        XCTAssertTrue(app.zoomTreemap(to: inner, origin: .command))
        app.selection.select(inner, origin: .tree)
        await a.moveToTrash(event: nil)?.value
        XCTAssertEqual(app.selection.zoomRoot, big, "widened to the parent")
        XCTAssertTrue(app.tree!.isVisible(app.selection.zoomRoot))
        await a.undo()?.value
        XCTAssertEqual(app.selection.selected, inner)
        XCTAssertTrue(app.tree!.isVisible(inner))
    }
}
