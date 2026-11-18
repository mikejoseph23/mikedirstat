import AppKit
import Darwin
import DirStatCore
import XCTest
@testable import DirStatUI

/// What the model says about one visible node, for comparing states (keyed by path, not ID, so
/// a fresh scan of the same folder compares equal).
struct NodeState: Equatable, CustomStringConvertible {
    var size: UInt64
    var items: UInt32
    var isHardLinkOwner: Bool?
    var description: String { "size \(size), items \(items), owner \(String(describing: isHardLinkOwner))" }
}

/// Everything a trash, undo or redo must keep exact: every visible node's size and item count,
/// hard link ownership, and the per-extension file counts and bytes.
struct ModelState: Equatable {
    var nodes: [String: NodeState] = [:]
    var extFiles: [String: UInt64] = [:]
    var extBytes: [String: UInt64] = [:]
    var rootSize: UInt64 = 0
    var rootItems: UInt32 = 0

    init(_ tree: FileTree) {
        rootSize = tree.size[0]
        rootItems = tree.itemCount[0]
        for i in 0 ..< tree.count where tree.isVisible(NodeID(i)) {
            let id = NodeID(i)
            let info = tree.nodeFlags(id).contains(.hardLink) ? tree.hardLinkInfo(id) : nil
            nodes[tree.path(of: id)] = NodeState(size: tree.size[i], items: tree.itemCount[i], isHardLinkOwner: info?.isOwner)
        }
        if let stats = tree.extensionStats {
            for (k, name) in tree.extensions.enumerated() where k < stats.files.count {
                if stats.files[k] != 0 || stats.bytes[k] != 0 {
                    extFiles[name] = stats.files[k]
                    extBytes[name] = stats.bytes[k]
                }
            }
        }
    }
}

/// One entry of a folder walked with `lstat`. The inode is kept so "the exact prior state on
/// disk" includes the same file coming back (a rename keeps it).
struct DiskEntry: Equatable {
    var inode: UInt64
    var bytes: Int64
    var isDirectory: Bool
}

/// Shared setup of the integration tests: a temporary folder with a known tree, scanned for
/// real, and the real Trash. Every trashed item carries a per-test token and `tearDown`
/// removes only those from `~/.Trash`.
@MainActor
class ActionsTestBase: XCTestCase {
    var root = ""
    var token = ""
    var suite = ""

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
        // A test may leave a read-only or unreadable folder behind.
        restorePermissions(root)
        try? FileManager.default.removeItem(atPath: root)
        UserDefaults().removePersistentDomain(forName: suite)
        // Only items this test created: their names carry the token.
        let trash = NSHomeDirectory() + "/.Trash"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: trash)) ?? [] where name.contains(token) {
            let path = trash + "/" + name
            restorePermissions(path)
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private func restorePermissions(_ path: String) {
        guard let walker = FileManager.default.enumerator(atPath: path) else { return }
        chmod(path, 0o755)
        for case let rel as String in walker {
            var st = stat()
            if lstat(path + "/" + rel, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR { chmod(path + "/" + rel, 0o755) }
        }
    }

    /// `rel` with every component tagged with the token ("big/a.txt" -> "big-<t>/a-<t>.txt").
    func p(_ rel: String) -> String {
        root + "/" + tagged(rel)
    }

    func tagged(_ rel: String) -> String {
        rel.split(separator: "/").map { comp -> String in
            let s = String(comp)
            let ext = (s as NSString).pathExtension
            let stem = (s as NSString).deletingPathExtension
            return ext.isEmpty ? "\(stem)-\(token)" : "\(stem)-\(token).\(ext)"
        }.joined(separator: "/")
    }

    func makeApp(hook: (@Sendable (String) -> Int32)? = nil) -> AppState {
        var o = ScanOptions()
        o.nodeCapacity = 1 << 14
        o.openHook = hook
        return AppState(defaults: UserDefaults(suiteName: suite)!,
                        probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in 0 },
                        scanOptions: o, usesTimer: false)
    }

    func scanToLoaded(_ app: AppState, path: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.startScan(path: path ?? root), file: file, line: line)
        scanToLoadedAfterStart(app)
        XCTAssertTrue(app.state.isLoaded, "\(app.state)", file: file, line: line)
    }

    func scanToLoadedAfterStart(_ app: AppState) {
        let deadline = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.finalizeNow()
    }

    func node(_ app: AppState, _ rel: String) -> NodeID {
        app.tree!.node(atPath: p(rel))!
    }

    func exists(_ rel: String) -> Bool { ActionRules.exists(p(rel)) }

    /// Every entry under `folder` (default: the test root) by relative path, from `lstat`.
    func diskState(of folder: String? = nil) -> [String: DiskEntry] {
        let base = folder ?? root
        var out: [String: DiskEntry] = [:]
        guard let walker = FileManager.default.enumerator(atPath: base) else { return out }
        for case let rel as String in walker {
            var st = stat()
            guard lstat(base + "/" + rel, &st) == 0 else { continue }
            out[rel] = DiskEntry(inode: UInt64(st.st_ino), bytes: Int64(st.st_size), isDirectory: (st.st_mode & S_IFMT) == S_IFDIR)
        }
        return out
    }

    /// The model of a brand new scan of the test folder: what the incrementally maintained
    /// model must equal after any sequence of trashes and undos.
    func freshModelState() -> ModelState {
        let other = makeApp()
        scanToLoaded(other)
        return ModelState(other.tree!)
    }

    /// The path of a trashed item inside the Trash folder of the last trash.
    func trashPath(_ a: FileActions, _ rel: String) -> String? {
        a.lastTrashFolder.map { $0.appendingPathComponent((tagged(rel) as NSString).lastPathComponent).path }
    }
}
