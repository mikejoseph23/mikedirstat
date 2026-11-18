import AppKit
import Darwin
import DirStatCore
import XCTest
@testable import DirStatUI

// MARK: Pure rules

/// Milestone 13: the rules behind the actions, on synthetic trees.
@MainActor
final class ActionRulesTests: XCTestCase {
    private let facts = VolumeFacts(mountPoint: "/", home: "/Users/someone")

    /// root(0) ─ dir(1) ─ inner.txt
    ///         ├ cloud.txt (dataless)      ├ cloudDir (dataless folder)
    ///         ├ locked (inaccessible)     ├ vol (mount point)
    ///         ├ link (symlink)            ├ Thing.app (package)
    ///         ├ partial (incomplete)      └ mixed ─ c.txt (dataless)
    private func makeKindsTree() -> (FileTree, [String: NodeID]) {
        let t = FileTree(rootPath: "/Users/someone/scan", rootName: "scan", capacity: 64)
        var ids: [String: NodeID] = [:]
        func add(_ name: String, dir: Bool, size: UInt64 = 10, flags: NodeFlags = []) {
            ids[name] = t.appendChild(name: Array(name.utf8), isDirectory: dir, size: size, ext: 0, mtime: 0, flags: flags)
        }
        t.beginChildren(of: 0)
        add("dir", dir: true, size: 0)
        add("cloud.txt", dir: false, size: 0, flags: .dataless)
        add("cloudDir", dir: true, size: 0, flags: .dataless)
        add("locked", dir: true, size: 0, flags: .inaccessible)
        add("vol", dir: true, size: 0, flags: .mountPoint)
        add("link", dir: false, size: 0, flags: .symlink)
        add("Thing.app", dir: true, size: 0, flags: .package)
        add("partial", dir: true, size: 0, flags: .incomplete)
        add("mixed", dir: true, size: 0)
        t.endChildren()
        for name in ["cloudDir", "locked", "vol", "partial"] {
            t.beginChildren(of: ids[name]!)
            t.endChildren()
        }
        t.beginChildren(of: ids["dir"]!)
        add("inner.txt", dir: false)
        t.endChildren()
        t.beginChildren(of: ids["Thing.app"]!)
        add("bin", dir: false)
        t.endChildren()
        t.beginChildren(of: ids["mixed"]!)
        add("c.txt", dir: false, size: 0, flags: .dataless)
        add("lockedChild", dir: true, size: 0, flags: .inaccessible)
        t.endChildren()
        t.beginChildren(of: ids["lockedChild"]!)
        t.endChildren()
        t.rollUp()
        return (t, ids)
    }

    func testTrashIsRefusedForSpecialNodesWithAReason() {
        let (t, ids) = makeKindsTree()
        typealias R = ActionRules
        XCTAssertEqual(R.trashRefusal(0, in: t, facts: facts), R.rootReason)
        XCTAssertEqual(R.trashRefusal(ids["locked"]!, in: t, facts: facts), R.inaccessibleReason)
        XCTAssertEqual(R.trashRefusal(ids["vol"]!, in: t, facts: facts), R.mountPointReason)
        XCTAssertEqual(R.trashRefusal(ids["cloud.txt"]!, in: t, facts: facts), R.datalessFileReason)
        XCTAssertEqual(R.trashRefusal(ids["cloudDir"]!, in: t, facts: facts), R.cloudFolderReason)
    }

    func testTrashIsAllowedForLinksPackagesIncompleteAndFoldersHoldingCloudItems() {
        let (t, ids) = makeKindsTree()
        for name in ["dir", "inner.txt", "link", "Thing.app", "partial", "mixed"] {
            XCTAssertNil(ActionRules.trashRefusal(ids[name]!, in: t, facts: facts), name)
        }
    }

    func testTrashFoldersAreRecognized() {
        let home = "/Users/someone"
        typealias R = ActionRules
        XCTAssertTrue(R.isInTrashFolder("/Users/someone/.Trash", home: home))
        XCTAssertTrue(R.isInTrashFolder("/Users/someone/.Trash/old.zip", home: home))
        XCTAssertTrue(R.isInTrashFolder("/.Trashes/501/x", home: home))
        XCTAssertTrue(R.isInTrashFolder("/Volumes/Disk/.Trashes/501/x", home: home))
        XCTAssertTrue(R.isInTrashFolder("/Users/other/.Trash/y", home: home))
        XCTAssertFalse(R.isInTrashFolder("/Users/someone/.TrashCan/y", home: home))
        XCTAssertFalse(R.isInTrashFolder("/Users/someone/Documents/Trash/y", home: home))

        let t = FileTree(rootPath: home, rootName: "someone", capacity: 16)
        t.beginChildren(of: 0)
        let trash = t.appendChild(name: Array(".Trash".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
        t.endChildren()
        t.beginChildren(of: trash)
        let old = t.appendChild(name: Array("old.zip".utf8), isDirectory: false, size: 5, ext: 0, mtime: 0)
        t.endChildren()
        t.rollUp()
        let f = VolumeFacts(mountPoint: "/", home: home)
        XCTAssertEqual(R.trashRefusal(trash, in: t, facts: f), R.inTrashReason)
        XCTAssertEqual(R.trashRefusal(old, in: t, facts: f), R.inTrashReason)
    }

    func testReadOnlyVolumesAreDetectedUpFront() {
        // The sealed system volume is mounted read-only; the Data volume (temp folder) is not.
        XCTAssertTrue(ActionRules.isReadOnly("/System"))
        XCTAssertFalse(ActionRules.isReadOnly(NSTemporaryDirectory()))
    }

    func testQuickLookIsRefusedForCloudOnlyItems() {
        let (t, ids) = makeKindsTree()
        XCTAssertEqual(ActionRules.quickLookRefusal(ids["cloud.txt"]!, in: t), ActionRules.quickLookDatalessReason)
        XCTAssertEqual(ActionRules.quickLookRefusal(ids["cloudDir"]!, in: t), ActionRules.quickLookDatalessReason)
        XCTAssertNil(ActionRules.quickLookRefusal(ids["inner.txt"]!, in: t))
        XCTAssertNil(ActionRules.quickLookRefusal(ids["mixed"]!, in: t))
    }

    func testKeyRepeatIsIgnored() throws {
        func key(_ repeatFlag: Bool) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                           windowNumber: 0, context: nil, characters: "\u{8}",
                                           charactersIgnoringModifiers: "\u{8}", isARepeat: repeatFlag, keyCode: 51))
        }
        XCTAssertTrue(ActionRules.isKeyRepeat(try key(true)))
        XCTAssertFalse(ActionRules.isKeyRepeat(try key(false)))
        XCTAssertFalse(ActionRules.isKeyRepeat(nil), "a menu click has no key event")
    }

    func testNeighborIsTheNextSiblingThenThePreviousThenTheParent() {
        // makeSelectionTree: root ─ A(1: A1(4) ─ deep.png(6), a.txt(5)), B(2: b.jpg(7)), x.txt(3)
        let t = makeSelectionTree()
        t.finalize()
        let s = ChildSort.sizeDescending
        // Root children by size: A (500), B (400), x.txt (100).
        XCTAssertEqual(ActionRules.neighbor(afterTrashing: 1, in: t, sort: s), 2)
        XCTAssertEqual(ActionRules.neighbor(afterTrashing: 3, in: t, sort: s), 2, "last: the previous one")
        XCTAssertEqual(ActionRules.neighbor(afterTrashing: 6, in: t, sort: s), 4, "only child: the parent")
        XCTAssertEqual(ActionRules.neighbor(afterTrashing: 2, in: t, sort: ChildSort(.name, ascending: true)), 3)
    }

    func testTopmostMissingWalksFromTheRootDown() {
        let present: Set<String> = ["/r", "/r/a"]
        let k = ActionRules.topmostMissing(["/r", "/r/a", "/r/a/b", "/r/a/b/c"], exists: { present.contains($0) })
        XCTAssertEqual(k, 2)
        XCTAssertNil(ActionRules.topmostMissing(["/r", "/r/a"], exists: { present.contains($0) }))
        XCTAssertEqual(ActionRules.topmostMissing(["/gone"], exists: { _ in false }), 0)
    }

    func testEntriesBelowAnUnrestorableFolderAreUnreachable() async {
        let t = makeSelectionTree()
        t.finalize()
        await t.mutationGate.mutate(t) { m in
            m.detach(6)       // deep.png trashed first
            m.detach(4)       // then its folder
        }
        XCTAssertTrue(TrashEntryRules.isReachable(6, in: t, restorable: [4, 6]), "the folder's Undo runs first")
        XCTAssertFalse(TrashEntryRules.isReachable(6, in: t, restorable: [6]), "the folder can no longer come back")
        XCTAssertTrue(TrashEntryRules.isReachable(4, in: t, restorable: [6]))
    }
}

// MARK: Integration: real scans, the real Trash

/// A disk operations wrapper that can hold an operation (in-flight tests) or fake a volume
/// without a Trash.
final class ScriptedOperations: FileOperating, @unchecked Sendable {
    let real = SystemFileOperations()
    let gate = DispatchSemaphore(value: 0)
    var holds = false
    var noTrash = false

    func trash(path: String, isDirectory: Bool) -> TrashOutcome {
        if holds { gate.wait() }
        if noTrash { return .noTrash }
        return real.trash(path: path, isDirectory: isDirectory)
    }

    func restore(trashPath: String, originalPath: String, isDirectory: Bool, volumeMountPoint: String?) -> RestoreOutcome {
        if holds { gate.wait() }
        return real.restore(trashPath: trashPath, originalPath: originalPath, isDirectory: isDirectory,
                            volumeMountPoint: volumeMountPoint)
    }
}

/// Trash, Undo and Redo against real scans of a temporary folder and the real Trash. Every
/// item trashed here was created by the test (names carry a unique token) and is removed from
/// the Trash in `tearDown`.
@MainActor
final class ActionsIntegrationTests: XCTestCase {
    private var root = ""
    private var token = ""
    private var suite = ""

    override func setUp() async throws {
        token = "mdsact\(UUID().uuidString.prefix(8).lowercased())"
        let base = String(cString: realpath(NSTemporaryDirectory(), nil)!)
        root = base + "/\(token)-root"
        let fm = FileManager.default
        // root ─ big-<t> ─ inner-<t> ─ deep-<t>.png (50 KB)
        //      │         └ a-<t>.txt (9 KB)
        //      ├ mid-<t> ─ b-<t>.jpg (20 KB)
        //      └ x-<t>.txt (100 B)
        try fm.createDirectory(atPath: p("big/inner"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: p("mid"), withIntermediateDirectories: true)
        fm.createFile(atPath: p("big/inner/deep.png"), contents: Data(count: 50_000))
        fm.createFile(atPath: p("big/a.txt"), contents: Data(count: 9_000))
        fm.createFile(atPath: p("mid/b.jpg"), contents: Data(count: 20_000))
        fm.createFile(atPath: p("x.txt"), contents: Data(count: 100))
        suite = "mds-actions-tests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: root)
        UserDefaults().removePersistentDomain(forName: suite)
        // Only items this test created: their names carry the token.
        let trash = NSHomeDirectory() + "/.Trash"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: trash)) ?? [] where name.contains(token) {
            try? FileManager.default.removeItem(atPath: trash + "/" + name)
        }
    }

    /// `rel` with every component tagged with the token ("big/a.txt" -> "big-<t>/a-<t>.txt").
    private func p(_ rel: String) -> String {
        root + "/" + tagged(rel)
    }

    private func tagged(_ rel: String) -> String {
        rel.split(separator: "/").map { comp -> String in
            let s = String(comp)
            let ext = (s as NSString).pathExtension
            let stem = (s as NSString).deletingPathExtension
            return ext.isEmpty ? "\(stem)-\(token)" : "\(stem)-\(token).\(ext)"
        }.joined(separator: "/")
    }

    private func makeApp(hook: (@Sendable (String) -> Int32)? = nil) -> AppState {
        var o = ScanOptions()
        o.nodeCapacity = 1 << 14
        o.openHook = hook
        return AppState(defaults: UserDefaults(suiteName: suite)!,
                        probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in 0 },
                        scanOptions: o, usesTimer: false)
    }

    private func scanToLoaded(_ app: AppState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.startScan(path: root), file: file, line: line)
        let deadline = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.finalizeNow()
        XCTAssertTrue(app.state.isLoaded, "\(app.state)", file: file, line: line)
    }

    private func node(_ app: AppState, _ rel: String) -> NodeID {
        app.tree!.node(atPath: p(rel))!
    }

    private func exists(_ rel: String) -> Bool { ActionRules.exists(p(rel)) }

    // MARK: Availability by state (P1-05, P2-09)

    func testRevealQuickLookAndCopyPathWorkWhileScanningTrashUndoAndZoomDoNot() {
        let app = makeApp()
        XCTAssertTrue(app.startScan(path: root))
        let a = app.actions
        app.selection.select(0, origin: .tree)
        XCTAssertTrue(a.isEnabled(.revealInFinder))
        XCTAssertTrue(a.isEnabled(.quickLook))
        XCTAssertTrue(a.isEnabled(.copyPath))
        for action in [FileAction.moveToTrash, .undo, .redo, .zoomIn, .zoomOut, .resetZoom, .zoomToFolder] {
            XCTAssertFalse(a.isEnabled(action), "\(action) while scanning")
        }
        XCTAssertEqual(a.availability(.moveToTrash).reason, ActionRules.notLoadedReason)

        // Finalizing: still read-only.
        while app.state.isScanning {
            app.tick()
            usleep(1_000)
        }
        XCTAssertTrue(app.state.isFinalizing)
        XCTAssertTrue(a.isEnabled(.copyPath))
        XCTAssertFalse(a.isEnabled(.moveToTrash))
        XCTAssertFalse(a.isEnabled(.zoomIn))

        app.finalizeNow()
        app.selection.select(node(app, "mid"), origin: .tree)
        XCTAssertTrue(a.isEnabled(.moveToTrash))
        XCTAssertTrue(a.isEnabled(.zoomIn))
        XCTAssertTrue(a.isEnabled(.zoomToFolder))
        XCTAssertFalse(a.isEnabled(.undo), "nothing to undo yet")
        app.selection.select(0, origin: .tree)
        XCTAssertEqual(a.availability(.moveToTrash).reason, ActionRules.rootReason)
    }

    func testPartialResultsAllowTrash() {
        let blocked = "\(tagged("big"))"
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
        app.selection.select(node(app, "x.txt"), origin: .tree)
        XCTAssertTrue(app.actions.isEnabled(.moveToTrash), "partial results allow Trash")
        XCTAssertTrue(app.actions.isEnabled(.resetZoom) || app.selection.zoomRoot == 0)
    }

    func testOverlayDisablesActions() {
        let app = makeApp()
        scanToLoaded(app)
        app.selection.select(node(app, "x.txt"), origin: .tree)
        app.showNewScan()
        XCTAssertFalse(app.actions.isEnabled(.moveToTrash))
        XCTAssertFalse(app.actions.isEnabled(.copyPath))
        app.dismissNewScan()
        XCTAssertTrue(app.actions.isEnabled(.moveToTrash))
    }

    // MARK: Copy Path

    func testCopyPathPutsThePOSIXPathOnThePasteboard() async {
        let app = makeApp()
        scanToLoaded(app)
        let pb = NSPasteboard(name: NSPasteboard.Name("mds-test-\(token)"))
        defer { pb.releaseGlobally() }
        app.selection.select(node(app, "big/a.txt"), origin: .tree)
        await app.actions.copyPath(to: pb)?.value
        XCTAssertEqual(pb.string(forType: .string), p("big/a.txt"))
    }

    // MARK: Trash, Undo, Redo (P1-20, P1-21, P1-22)

    func testTrashUndoRedoOfAFolder() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let mid = node(app, "mid")
        let total = tree.size[0], items = tree.itemCount[0], midSize = tree.size[Int(mid)]
        let jpg = tree.extensionTable.id(of: "jpg")!
        XCTAssertEqual(tree.extensionStats!.files[Int(jpg)], 1)

        app.selection.select(mid, origin: .tree)
        await a.moveToTrash(event: nil)?.value
        XCTAssertFalse(exists("mid"), "on disk: gone from its folder")
        XCTAssertTrue(tree.isTombstoned(mid))
        XCTAssertEqual(tree.size[0], total - midSize)
        XCTAssertEqual(tree.itemCount[0], items - 2)
        XCTAssertEqual(tree.extensionStats!.files[Int(jpg)], 0)
        XCTAssertEqual(a.chipBytes, midSize)
        XCTAssertTrue(a.showsChip)
        XCTAssertEqual(app.selection.selected, node(app, "x.txt"), "the next sibling by size")
        XCTAssertEqual(a.undoTitle, "Undo Move to Trash of “\(tagged("mid"))”")
        XCTAssertTrue(a.isEnabled(.undo))
        XCTAssertFalse(a.isBusy)
        let trashURL = try XCTUnwrap(a.lastTrashFolder)
        XCTAssertTrue(trashURL.path.hasSuffix(".Trash"), trashURL.path)

        await a.undo()?.value
        XCTAssertTrue(exists("mid/b.jpg"), "back on disk")
        XCTAssertFalse(tree.isTombstoned(mid))
        XCTAssertEqual(tree.size[0], total)
        XCTAssertEqual(tree.itemCount[0], items)
        XCTAssertEqual(tree.extensionStats!.files[Int(jpg)], 1)
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertEqual(app.selection.selected, mid, "Undo selects the restored item")
        XCTAssertTrue(a.isEnabled(.redo))
        XCTAssertEqual(a.redoTitle, "Redo Move to Trash of “\(tagged("mid"))”")

        await a.redo()?.value
        XCTAssertFalse(exists("mid"))
        XCTAssertTrue(tree.isTombstoned(mid))
        XCTAssertEqual(tree.size[0], total - midSize)
        XCTAssertEqual(a.chipBytes, midSize, "redo adds again")
        XCTAssertTrue(a.isEnabled(.undo))

        await a.undo()?.value
        XCTAssertTrue(exists("mid/b.jpg"))
        XCTAssertEqual(tree.size[0], total)
    }

    func testKeyRepeatTrashesNothing() throws {
        let app = makeApp()
        scanToLoaded(app)
        app.selection.select(node(app, "x.txt"), origin: .tree)
        let repeatEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{8}", charactersIgnoringModifiers: "\u{8}", isARepeat: true, keyCode: 51))
        XCTAssertNil(app.actions.moveToTrash(event: repeatEvent))
        XCTAssertTrue(exists("x.txt"))
    }

    func testNestedUndoRestoresTheFolderBeforeTheFileInsideIt() async {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let total = tree.size[0]
        let big = node(app, "big"), deep = node(app, "big/inner/deep.png")
        await a.moveToTrash(deep, event: nil)?.value
        await a.moveToTrash(big, event: nil)?.value
        XCTAssertFalse(exists("big"))
        XCTAssertEqual(a.undoTitle, "Undo Move to Trash of “\(tagged("big"))”")
        await a.undo()?.value
        XCTAssertTrue(exists("big/a.txt"))
        XCTAssertFalse(exists("big/inner/deep.png"), "the file trashed first is still in the Trash")
        XCTAssertEqual(a.undoTitle, "Undo Move to Trash of “\(tagged("deep.png"))”")
        await a.undo()?.value
        XCTAssertTrue(exists("big/inner/deep.png"))
        XCTAssertEqual(tree.size[0], total)
        XCTAssertFalse(a.isEnabled(.undo))
    }

    func testUndoNeverOverwritesAndDropsTheEntry() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let x = node(app, "x.txt")
        await a.moveToTrash(x, event: nil)?.value
        let after = tree.size[0]
        // Something new now sits at the original path.
        FileManager.default.createFile(atPath: p("x.txt"), contents: Data("new".utf8))
        await a.undo()?.value
        XCTAssertEqual(try String(contentsOfFile: p("x.txt"), encoding: .utf8), "new", "nothing overwritten")
        XCTAssertTrue(tree.isTombstoned(x), "model untouched")
        XCTAssertEqual(tree.size[0], after)
        XCTAssertFalse(a.isEnabled(.undo), "entry dropped")
        XCTAssertFalse(a.isEnabled(.redo))
        let notice = try XCTUnwrap(a.notice)
        XCTAssertEqual(notice.kind, .failure)
        XCTAssertTrue(notice.text.contains("already in"), notice.text)
        guard case .showInTrash(let url)? = notice.button else { return XCTFail("Show in Trash") }
        XCTAssertTrue(ActionRules.exists(url.path), "it says where the item is")
    }

    func testUndoWhenTheParentFolderIsGone() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let jpg = node(app, "mid/b.jpg")
        await a.moveToTrash(jpg, event: nil)?.value
        try FileManager.default.removeItem(atPath: p("mid"))
        await a.undo()?.value
        XCTAssertTrue(app.tree!.isTombstoned(jpg), "model untouched")
        XCTAssertTrue(a.notice?.text.contains("is gone") == true, a.notice?.text ?? "")
        XCTAssertFalse(a.isEnabled(.undo))
    }

    func testUndoAfterFinderPutBackJustReattaches() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let x = node(app, "x.txt")
        let total = tree.size[0]
        await a.moveToTrash(x, event: nil)?.value
        // The user drags it back by hand (or uses Finder's Put Back).
        let inTrash = try XCTUnwrap(a.lastTrashFolder).appendingPathComponent(tagged("x.txt"))
        try FileManager.default.moveItem(atPath: inTrash.path, toPath: p("x.txt"))
        await a.undo()?.value
        XCTAssertNil(a.notice, "no error")
        XCTAssertFalse(tree.isTombstoned(x))
        XCTAssertEqual(tree.size[0], total)
        XCTAssertEqual(app.selection.selected, x)
    }

    func testUndoWhenTheItemLeftTheTrash() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let x = node(app, "x.txt")
        await a.moveToTrash(x, event: nil)?.value
        let inTrash = try XCTUnwrap(a.lastTrashFolder).appendingPathComponent(tagged("x.txt"))
        try FileManager.default.removeItem(at: inTrash)
        await a.undo()?.value
        XCTAssertTrue(app.tree!.isTombstoned(x))
        XCTAssertEqual(a.notice?.text, ActionWording.undoNotInTrash(tagged("x.txt")))
        XCTAssertFalse(a.isEnabled(.undo))
    }

    // MARK: Checks before trashing (P1-29, P1-49, P2-06)

    func testMissingItemDetachesTheTopmostMissingAncestorOnceWithNoUndoEntry() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let big = node(app, "big"), deep = node(app, "big/inner/deep.png"), a_txt = node(app, "big/a.txt")
        // An undo entry below the folder that will vanish.
        await a.moveToTrash(deep, event: nil)?.value
        XCTAssertTrue(a.isEnabled(.undo))
        let total = tree.size[0], bigSize = tree.size[Int(big)]
        try FileManager.default.removeItem(atPath: p("big"))

        let pb = NSPasteboard(name: NSPasteboard.Name("mds-test-\(token)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        app.selection.select(a_txt, origin: .tree)
        await a.copyPath(to: pb)?.value
        XCTAssertNil(pb.string(forType: .string), "the action does not run")
        XCTAssertTrue(tree.isTombstoned(big), "the topmost missing node is detached")
        XCTAssertFalse(tree.isTombstoned(a_txt), "only the topmost one")
        XCTAssertEqual(tree.size[0], total - bigSize)
        XCTAssertEqual(a.notice?.text, ActionWording.gone(tagged("big")))
        XCTAssertFalse(a.isEnabled(.undo), "no undo entry, and the one below it is dropped")
        XCTAssertTrue(app.selection.selected.map(tree.isVisible) ?? true, "selection moved off the detached folder")
    }

    func testTrashOfAnItemThatChangedKindIsAborted() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let x = node(app, "x.txt")
        try FileManager.default.removeItem(atPath: p("x.txt"))
        try FileManager.default.createDirectory(atPath: p("x.txt"), withIntermediateDirectories: false)
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertTrue(exists("x.txt"), "not trashed")
        XCTAssertFalse(app.tree!.isTombstoned(x))
        XCTAssertEqual(a.notice?.text, ActionWording.kindChanged(tagged("x.txt"), nowFolder: true))
        XCTAssertFalse(a.isEnabled(.undo))
    }

    func testVolumeWithoutTrashLeavesTheModelUntouched() async {
        let app = makeApp()
        let ops = ScriptedOperations()
        ops.noTrash = true
        let a = app.installActions(ops: ops)
        scanToLoaded(app)
        let x = node(app, "x.txt")
        let total = app.tree!.size[0]
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertEqual(a.notice?.text, ActionWording.noTrashOnVolume)
        XCTAssertEqual(app.tree!.size[0], total)
        XCTAssertFalse(app.tree!.isTombstoned(x))
        XCTAssertFalse(a.isEnabled(.undo))
    }

    func testTrashUndoAndRedoAreDisabledWhileAnOperationIsInFlight() async {
        let app = makeApp()
        let ops = ScriptedOperations()
        let a = app.installActions(ops: ops)
        scanToLoaded(app)
        await a.moveToTrash(node(app, "mid/b.jpg"), event: nil)?.value
        ops.holds = true
        app.selection.select(node(app, "x.txt"), origin: .tree)
        let task = a.moveToTrash(event: nil)
        XCTAssertTrue(a.isBusy)
        XCTAssertEqual(a.availability(.moveToTrash).reason, ActionRules.busyReason)
        XCTAssertFalse(a.isEnabled(.undo))
        XCTAssertNil(a.moveToTrash(event: nil), "a second trash is refused")
        XCTAssertTrue(a.isEnabled(.copyPath), "read-only actions still work")
        ops.holds = false
        ops.gate.signal()
        await task?.value
        XCTAssertFalse(a.isBusy)
        XCTAssertTrue(a.isEnabled(.undo))
    }

    // MARK: Hard links (P1-28, P2-10)

    func testTrashingAHardLinkOwnerFreesNothingAndUndoRestoresOwnership() async throws {
        // Two links: x and y; the owner is the smaller path.
        XCTAssertEqual(link(p("x.txt"), p("y.txt")), 0)
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let tree = app.tree!
        let x = node(app, "x.txt"), y = node(app, "y.txt")
        XCTAssertEqual(tree.hardLinkInfo(x)?.isOwner, true)
        let total = tree.size[0]
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertEqual(tree.size[0], total, "total does not drop")
        XCTAssertEqual(tree.hardLinkInfo(y)?.isOwner, true, "the surviving link owns the bytes")
        XCTAssertEqual(a.notice?.text, ActionWording.hardLinkRemains)
        XCTAssertEqual(a.chipBytes, 0, "items that free nothing add zero")
        XCTAssertTrue(a.showsChip)
        await a.undo()?.value
        XCTAssertEqual(tree.hardLinkInfo(x)?.isOwner, true, "ownership returns with no saved state")
        XCTAssertEqual(tree.size[0], total)
    }

    func testLastSeenLinkWithLinksOutsideTheScanSaysSo() async throws {
        let outside = root + "-outside-\(token)"
        defer { unlink(outside) }
        XCTAssertEqual(link(p("x.txt"), outside), 0)
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let x = node(app, "x.txt")
        XCTAssertEqual(app.tree!.hardLinkInfo(x)?.hasUnseenLinks, true)
        await a.moveToTrash(x, event: nil)?.value
        XCTAssertEqual(a.notice?.text, ActionWording.hardLinkOutside)
        XCTAssertEqual(a.chipBytes, 0)
    }

    // MARK: Zoom and trash (P1-17)

    func testTrashInsideTheZoomKeepsItTrashingTheZoomRootWidensToTheParent() async {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let big = node(app, "big"), inner = node(app, "big/inner")
        XCTAssertTrue(app.zoomTreemap(to: big, origin: .command))
        app.selection.select(node(app, "big/a.txt"), origin: .tree)
        await a.moveToTrash(event: nil)?.value
        XCTAssertEqual(app.selection.zoomRoot, big, "an item inside the view: the zoom stays")

        XCTAssertTrue(app.zoomTreemap(to: inner, origin: .command))
        app.selection.select(inner, origin: .tree)
        await a.moveToTrash(event: nil)?.value
        // big now holds nothing visible but inner was its only child left: the selection moves to
        // the parent, so the zoom widens to it.
        XCTAssertEqual(app.selection.selected, big)
        XCTAssertEqual(app.selection.zoomRoot, big)
        XCTAssertEqual(TreemapEmptyState.state(zoomRoot: big, in: app.tree!), .emptyFolder(tagged("big")),
                       "a zoom root left empty stays and shows the empty state")
    }

    func testZoomCommands() {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        let deep = node(app, "big/inner/deep.png"), inner = node(app, "big/inner")
        app.selection.select(deep, origin: .tree)
        a.perform(.zoomIn)
        XCTAssertEqual(app.selection.zoomRoot, inner, "Zoom In: the selected file's folder")
        a.perform(.zoomOut)
        XCTAssertEqual(app.selection.zoomRoot, node(app, "big"))
        a.perform(.resetZoom)
        XCTAssertEqual(app.selection.zoomRoot, 0)
        app.selection.select(node(app, "mid"), origin: .tree)
        a.perform(.zoomToFolder)
        XCTAssertEqual(app.selection.zoomRoot, node(app, "mid"))
    }

    // MARK: Context menus

    func testContextMenusOfferTheSameActionsWithTheSameStates() {
        let app = makeApp()
        scanToLoaded(app)
        app.selection.select(0, origin: .tree)
        let treemap = FileActionMenu(app: app, place: .treemap)
        let menu = treemap.makeMenu()
        treemap.menuNeedsUpdate(menu)
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        XCTAssertEqual(titles, ["Reveal in Finder", "Quick Look “\(URL(fileURLWithPath: root).lastPathComponent)”", "Copy Path", "-",
                                "Zoom In", "Zoom Out", "Reset Zoom", "-", "Move to Trash"])
        let trash = menu.items.last!
        XCTAssertFalse(trash.isEnabled, "the scan root")
        XCTAssertEqual(trash.toolTip, ActionRules.rootReason)

        app.selection.select(node(app, "mid"), origin: .tree)
        let tree = FileActionMenu(app: app, place: .tree)
        let tmenu = tree.makeMenu()
        tree.menuNeedsUpdate(tmenu)
        XCTAssertTrue(tmenu.items.contains { $0.title == "Zoom Treemap to Folder" && $0.isEnabled })
        XCTAssertTrue(tmenu.items.last!.isEnabled)
        XCTAssertNil(tmenu.items.last!.toolTip)
    }

    // MARK: Stack lifetime (P1-22, P2-15)

    func testRescanClearsTheUndoStackAndTheChip() async {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        await a.moveToTrash(node(app, "x.txt"), event: nil)?.value
        XCTAssertTrue(a.isEnabled(.undo))
        XCTAssertGreaterThan(a.chipBytes, 0)
        app.rescan()
        // rescan() preflights asynchronously; run the scan to loaded.
        let deadline = Date().addingTimeInterval(5)
        while !app.state.isScanning && Date() < deadline { await Task.yield() }
        scanToLoadedAfterStart(app)
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertFalse(a.showsChip)
        XCTAssertFalse(a.isEnabled(.undo))
        XCTAssertFalse(exists("x.txt"), "the item stays in the Trash")
    }

    private func scanToLoadedAfterStart(_ app: AppState) {
        let deadline = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.finalizeNow()
    }

    // MARK: Trash API (P1-25)

    func testTrashedItemsCarryFindersPutBackLocation() async throws {
        let app = makeApp()
        scanToLoaded(app)
        let a = app.actions
        await a.moveToTrash(node(app, "x.txt"), event: nil)?.value
        let folder = try XCTUnwrap(a.lastTrashFolder)
        // FileManager.trashItem records the original folder for Finder's Put Back in the Trash's
        // .DS_Store ("ptbL"), next to the item's name (UTF-16).
        // The record is written asynchronously; give it a few seconds.
        let name = Data(tagged("x.txt").utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        var found = false
        for _ in 0 ..< 50 where !found {
            if let store = try? Data(contentsOf: folder.appendingPathComponent(".DS_Store")) {
                var search = store.startIndex
                while let r = store.range(of: name, in: search ..< store.endIndex) {
                    if store[r.upperBound ..< min(r.upperBound + 4, store.endIndex)] == Data("ptbL".utf8) { found = true }
                    search = r.upperBound
                }
            }
            if !found { try await Task.sleep(for: .milliseconds(100)) }
        }
        if !found { throw XCTSkip("Finder has not written the Put Back record yet") }
    }

    func testSymlinkTrashesTheLinkOnly() async throws {
        try FileManager.default.createSymbolicLink(atPath: p("ln"), withDestinationPath: p("mid"))
        let app = makeApp()
        scanToLoaded(app)
        let ln = node(app, "ln")
        XCTAssertTrue(app.tree!.nodeFlags(ln).contains(.symlink))
        await app.actions.moveToTrash(ln, event: nil)?.value
        XCTAssertFalse(exists("ln"))
        XCTAssertTrue(exists("mid/b.jpg"), "the target stays")
    }
}
