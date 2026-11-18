import Darwin
import DirStatCore
import XCTest
@testable import DirStatUI

/// A private attached copy of the fixture image for the action tests (P1-60), made the same
/// way as Milestone 6's: `make-fixtures.sh --attach DIR` clones the images and attaches the
/// copy at `DIR` with `-nobrowse`. Never `/Volumes/MDSFixture`, which is reserved for hands-on
/// use. Detached in the test class's `tearDown()` and by an `atexit` backstop; a crash that
/// skips both is cleaned up by `make-fixtures.sh --clean`.
final class ActionsFixtureHost: @unchecked Sendable {
    static let shared = ActionsFixtureHost()

    private let lock = NSLock()
    private var mount: String?
    private var registered = false

    /// Repository root, from this file's location (`Tests/DirStatUITests/...`).
    private static let repoRoot: String = {
        var u = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 3 { u.deleteLastPathComponent() }
        return u.path
    }()

    /// `MDS_FIXTURE_DIR`, else `build/fixtures` of this checkout or of a parent checkout (a
    /// worktree lives inside the main repo).
    private static let imageDirectory: String? = {
        if let e = ProcessInfo.processInfo.environment["MDS_FIXTURE_DIR"], !e.isEmpty {
            return FileManager.default.fileExists(atPath: e + "/fixture.dmg") ? e : nil
        }
        var dir = repoRoot
        for _ in 0 ..< 6 {
            let c = dir + "/build/fixtures"
            if FileManager.default.fileExists(atPath: c + "/fixture.dmg") { return c }
            dir = (dir as NSString).deletingLastPathComponent
            if dir == "/" || dir.isEmpty { break }
        }
        return nil
    }()

    private static func run(_ args: [String]) throws -> (status: Int32, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [repoRoot + "/scripts/make-fixtures.sh"] + args
        var env = ProcessInfo.processInfo.environment
        if let d = imageDirectory { env["MDS_FIXTURE_DIR"] = d }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        _ = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: e, as: UTF8.self))
    }

    /// The mount point of this process's private copy (attached on first use), or a skip.
    func mountPoint() throws -> String {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") else {
            throw XCTSkip("hdiutil is not available on this machine; fixture image tests skipped")
        }
        guard Self.imageDirectory != nil else {
            throw XCTSkip("fixture images not found; run ./scripts/make-fixtures.sh once to build them (or set MDS_FIXTURE_DIR)")
        }
        lock.lock()
        defer { lock.unlock() }
        if let m = mount { return m }
        let real = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(real) }
        let dir = String(cString: real) + "/mds-actions-fixture-\(UUID().uuidString.prefix(8))"
        if !registered {
            registered = true
            atexit { ActionsFixtureHost.shared.detach() }
        }
        mount = dir  // registered first so a half-finished attach is still detached
        let r = try Self.run(["--attach", dir])
        guard r.status == 0 else { throw XCTSkip("make-fixtures.sh --attach failed: \(r.err)") }
        return dir
    }

    func detach() {
        lock.lock()
        let m = mount
        mount = nil
        lock.unlock()
        guard let m else { return }
        _ = try? Self.run(["--detach", m])
        rmdir(m)
    }
}

/// Milestone 14 (P1-60): the actions against the fixture image's real node kinds: a mount
/// point, an unreadable folder, hard links, clones, symlinks. The suite attaches its own copy.
@MainActor
final class ActionsFixtureTests: XCTestCase {
    private var mount = ""
    private var suite = ""

    override func setUp() async throws {
        mount = try ActionsFixtureHost.shared.mountPoint()
        suite = "mds-actions-fixture-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    nonisolated override class func tearDown() {
        ActionsFixtureHost.shared.detach()
    }

    private func loadedApp() -> AppState {
        var o = ScanOptions()
        o.nodeCapacity = 1 << 14
        let app = AppState(defaults: UserDefaults(suiteName: suite)!,
                           probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in 0 },
                           scanOptions: o, usesTimer: false)
        XCTAssertTrue(app.startScan(path: mount))
        let deadline = Date().addingTimeInterval(30)
        while app.state.isScanning && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.finalizeNow()
        XCTAssertTrue(app.state.isLoaded, "\(app.state)")
        return app
    }

    private func node(_ app: AppState, _ rel: String) throws -> NodeID {
        try XCTUnwrap(app.tree!.node(atPath: mount + "/" + rel), rel)
    }

    func testTheMountPointAndTheUnreadableFolderAreRefusedButCanBeRevealedAndCopied() throws {
        let app = loadedApp()
        let a = app.actions
        a.syncTree()
        let tree = app.tree!
        let nested = try node(app, "nested/mnt")
        XCTAssertTrue(tree.nodeFlags(nested).contains(.mountPoint))
        let rows: [(String, String, String)] = [
            ("nested/mnt", "mount point", ActionRules.mountPointReason),
        ]
        for (rel, label, reason) in rows {
            app.selection.select(try node(app, rel), origin: .tree)
            XCTAssertEqual(a.availability(.moveToTrash), .disabled(reason), label)
            XCTAssertTrue(a.isEnabled(.revealInFinder), label)
            XCTAssertTrue(a.isEnabled(.copyPath), label)
            XCTAssertTrue(a.isEnabled(.quickLook), label)
        }
        // The chmod 000 folder (skipped by the fixture script when run as root).
        if let locked = tree.node(atPath: mount + "/unreadable/locked"), tree.nodeFlags(locked).contains(.inaccessible) {
            app.selection.select(locked, origin: .tree)
            XCTAssertEqual(a.availability(.moveToTrash), .disabled(ActionRules.inaccessibleReason))
            XCTAssertTrue(a.isEnabled(.revealInFinder))
        }
        app.selection.select(0, origin: .tree)
        XCTAssertEqual(a.availability(.moveToTrash), .disabled(ActionRules.rootReason))
    }

    /// Trash, undo and redo of a hard link owner and a non-owner on the fixture's own volume
    /// (its Trash is the volume's `.Trashes`, which goes away with the detach).
    func testHardLinkedFixtureFilesTrashAndComeBackWithOwnership() async throws {
        let app = loadedApp()
        let a = app.actions
        let tree = app.tree!
        let total = tree.size[0]
        let owner = try node(app, "hardlinks/two/a.bin"), other = try node(app, "hardlinks/x/a-link.bin")
        XCTAssertEqual(tree.hardLinkInfo(owner)?.isOwner, true, "the smaller path owns the bytes")
        let allocated = tree.hardLinkInfo(owner)!.allocated
        XCTAssertGreaterThan(allocated, 0)

        await a.moveToTrash(other, event: nil)?.value
        XCTAssertEqual(a.notice?.kind, .info, a.notice?.text ?? "no notice; the trash may have failed")
        XCTAssertEqual(a.notice?.text, ActionWording.hardLinkRemains)
        XCTAssertEqual(tree.size[0], total, "total does not drop")
        XCTAssertEqual(a.chipBytes, 0)
        XCTAssertTrue(a.lastTrashFolder?.path.hasPrefix(mount) == true, "the fixture volume's own Trash: \(a.lastTrashFolder?.path ?? "none")")
        XCTAssertFalse(ActionRules.exists(mount + "/hardlinks/x/a-link.bin"))
        await a.undo()?.value
        XCTAssertTrue(ActionRules.exists(mount + "/hardlinks/x/a-link.bin"))
        XCTAssertEqual(tree.size[Int(other)], 0)
        XCTAssertEqual(tree.size[0], total)

        // The owner of the group of three goes: the next link takes over, then it comes back.
        let b1 = try node(app, "hardlinks/three/b.bin"), b2 = try node(app, "hardlinks/y/b-link1.bin")
        XCTAssertEqual(tree.hardLinkInfo(b1)?.isOwner, true)
        await a.moveToTrash(b1, event: nil)?.value
        XCTAssertEqual(tree.size[0], total, "two links remain")
        XCTAssertEqual(tree.hardLinkInfo(b2)?.isOwner, true)
        await a.undo()?.value
        XCTAssertEqual(tree.hardLinkInfo(b1)?.isOwner, true, "ownership returns")
        XCTAssertEqual(tree.size[0], total)
        await a.redo()?.value
        XCTAssertEqual(tree.hardLinkInfo(b2)?.isOwner, true)
        await a.undo()?.value
        XCTAssertEqual(tree.size[0], total)
    }

    func testTrashingAPlainFixtureFileMatchesAFreshScanAndUndoRestoresIt() async throws {
        let app = loadedApp()
        let a = app.actions
        let tree = app.tree!
        let big = try node(app, "plain/a-1000000.bin")
        let before = ModelState(tree)
        let size = tree.size[Int(big)]
        await a.moveToTrash(big, event: nil)?.value
        XCTAssertFalse(ActionRules.exists(mount + "/plain/a-1000000.bin"))
        XCTAssertEqual(tree.size[0], before.rootSize - size)
        XCTAssertEqual(a.chipBytes, size)
        let afterTrash = ModelState(tree)
        let fresh = loadedApp()
        // The first trash on a volume creates its (unreadable) `.Trashes` folder, which a new
        // scan counts as one more item in the root. Leave that folder out of both sides.
        func withoutTrashes(_ m: ModelState) -> ModelState {
            var m = m
            m.nodes.removeValue(forKey: mount + "/.Trashes")
            m.nodes[mount]?.items = 0
            m.rootItems = 0
            return m
        }
        XCTAssertEqual(withoutTrashes(afterTrash), withoutTrashes(ModelState(fresh.tree!)), "the model equals a fresh scan of the volume")
        await a.undo()?.value
        XCTAssertEqual(ModelState(tree), before)
        XCTAssertTrue(ActionRules.exists(mount + "/plain/a-1000000.bin"))
    }

    func testSymlinksInTheFixtureTrashTheLinkOnly() async throws {
        let app = loadedApp()
        let a = app.actions
        let tree = app.tree!
        let link = try node(app, "symlinks/link-to-dir")
        XCTAssertTrue(tree.nodeFlags(link).contains(.symlink))
        XCTAssertTrue(a.trashAvailability(link, in: tree).isEnabled)
        await a.moveToTrash(link, event: nil)?.value
        XCTAssertFalse(ActionRules.exists(mount + "/symlinks/link-to-dir"))
        XCTAssertTrue(ActionRules.exists(mount + "/plain/a-1000000.bin"), "the target folder is untouched")
        await a.undo()?.value
        XCTAssertTrue(ActionRules.exists(mount + "/symlinks/link-to-dir"))
    }
}
