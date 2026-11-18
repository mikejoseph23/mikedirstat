import DirStatCore
import XCTest
@testable import DirStatUI

/// Milestone 14: the zoom restore after a rescan that stopped early must not land in a folder
/// that was never scanned (the treemap would say "was not scanned" instead of showing the
/// scanned area).
@MainActor
final class RescanRestoreTests: XCTestCase {
    /// /r ─ A (listed, 10 bytes) ─ B (pending)
    ///     ├ Z (listed, no bytes) ─ Q (pending)
    ///     ├ P (pending)
    ///     └ E (listed, empty)
    private func makePartialTree() -> FileTree {
        let t = FileTree(rootPath: "/r", rootName: "r", capacity: 64)
        func add(_ name: String, dir: Bool, size: UInt64 = 0, flags: NodeFlags = []) -> NodeID {
            t.appendChild(name: Array(name.utf8), isDirectory: dir, size: size, ext: 0, mtime: 0, flags: flags)
        }
        t.beginChildren(of: 0)
        let a = add("A", dir: true), z = add("Z", dir: true), _ = add("P", dir: true), e = add("E", dir: true)
        t.endChildren()
        t.beginChildren(of: a)
        _ = add("a.bin", dir: false, size: 10)
        _ = add("B", dir: true)
        t.endChildren()
        t.beginChildren(of: z)
        _ = add("Q", dir: true)
        t.endChildren()
        t.beginChildren(of: e)
        t.endChildren()
        t.rollUp()
        return t
    }

    func testRestoreFallsBackFromFoldersTheScanNeverListed() throws {
        let t = makePartialTree()
        let a = try XCTUnwrap(t.node(atPath: "/r/A"))
        XCTAssertEqual(t.directoryState(try XCTUnwrap(t.node(atPath: "/r/P"))), .pending)
        XCTAssertGreaterThan(t.size[Int(a)], 0)

        // A folder that was listed and has bytes is restored.
        XCTAssertEqual(RescanRestore.deepestExisting("/r/A", in: t), a)
        // Never listed: the nearest scanned ancestor, or the root.
        XCTAssertEqual(RescanRestore.deepestExisting("/r/A/B", in: t), a)
        XCTAssertEqual(RescanRestore.deepestExisting("/r/A/B/deeper", in: t), a, "a path below a pending folder")
        XCTAssertEqual(RescanRestore.deepestExisting("/r/P", in: t), 0)
        // Listed but with nothing counted while its subfolders are unlisted: it looks empty only
        // because the scan stopped.
        XCTAssertEqual(RescanRestore.deepestExisting("/r/Z", in: t), 0)
        XCTAssertEqual(RescanRestore.deepestExisting("/r/Z/Q", in: t), 0)
        // A folder that is really empty (listed, nothing pending) stays restorable.
        let e = try XCTUnwrap(t.node(atPath: "/r/E"))
        XCTAssertEqual(RescanRestore.deepestExisting("/r/E", in: t), e)
        // Missing path: the deepest ancestor that exists; outside the tree: nil.
        XCTAssertEqual(RescanRestore.deepestExisting("/r/A/gone/x", in: t), a)
        XCTAssertNil(RescanRestore.deepestExisting("/elsewhere/x", in: t))
        XCTAssertEqual(RescanRestore.deepestExisting("/r", in: t), 0)
    }
}

/// The same rule end to end: a real rescan stopped before the zoomed folder was listed.
@MainActor
final class RescanRestoreIntegrationTests: ActionsTestBase {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool {
            lock.lock()
            defer { lock.unlock() }
            return on
        }

        func turnOn() {
            lock.lock()
            on = true
            lock.unlock()
        }
    }

    func testAStoppedRescanDoesNotZoomIntoAFolderItNeverListed() throws {
        let gate = Gate()
        let blocked = tagged("big")
        let app = makeApp(hook: { rel in
            if gate.isOn && rel == blocked { usleep(400_000) }
            return 0
        })
        scanToLoaded(app)
        let inner = node(app, "big/inner")
        XCTAssertTrue(app.zoomTreemap(to: inner, origin: .command))
        let restore = app.captureRestore(from: app.tree!)
        XCTAssertEqual(restore.zoomRootPath, p("big/inner"))

        gate.turnOn()
        XCTAssertTrue(app.startScan(path: root, restore: restore))
        let deadline = Date().addingTimeInterval(5)
        while app.tree?.directoryState(0) == .pending && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.stop()
        app.finalizeNow()
        XCTAssertEqual(app.state, .loaded(.partial(.stopped)))
        let tree = try XCTUnwrap(app.tree)
        let big = try XCTUnwrap(tree.node(atPath: p("big")))
        XCTAssertEqual(tree.directoryState(big), .pending, "the stopped scan never listed it")
        XCTAssertEqual(app.selection.zoomRoot, 0, "the treemap shows the scanned area, not a folder that was never scanned")
    }
}
