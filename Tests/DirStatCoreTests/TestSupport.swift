import Darwin
import Foundation
import XCTest
@testable import DirStatCore

/// A temporary directory tree for scanner tests, removed in `deinit`.
final class TempTree {
    let root: String

    init(_ name: String = #function) {
        // realpath, not resolvingSymlinksInPath (which strips /private).
        let tmp = FileManager.default.temporaryDirectory.path
        let real = realpath(tmp, nil)!
        let base = String(cString: real)
        free(real)
        let clean = name.filter { $0.isLetter || $0.isNumber }
        root = base + "/mds-test-\(clean)-\(UUID().uuidString.prefix(8))"
        try! FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    deinit {
        // Fast path first (a million-file tree must not be walked twice); on failure restore
        // permissions so removal works on chmod 000 folders.
        if (try? FileManager.default.removeItem(atPath: root)) != nil { return }
        if let e = FileManager.default.enumerator(atPath: root) {
            while let p = e.nextObject() as? String { chmod(root + "/" + p, 0o755) }
        }
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { rel.isEmpty ? root : root + "/" + rel }

    func dir(_ rel: String) {
        try! FileManager.default.createDirectory(atPath: path(rel), withIntermediateDirectories: true)
    }

    func file(_ rel: String, bytes: Int) {
        let p = path(rel)
        dir((rel as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x41, count: bytes))
    }

    func hardLink(_ existing: String, _ new: String) {
        dir((new as NSString).deletingLastPathComponent)
        XCTAssertEqual(link(path(existing), path(new)), 0)
    }

    func symlink(_ target: String, _ rel: String) {
        dir((rel as NSString).deletingLastPathComponent)
        XCTAssertEqual(Darwin.symlink(target, path(rel)), 0)
    }

    /// du-style ground truth: allocated bytes of files and symlinks, each inode once.
    func groundTruth() -> (bytes: UInt64, items: Int) {
        var seen = Set<UInt64>()
        var bytes: UInt64 = 0
        var items = 0
        let e = FileManager.default.enumerator(atPath: root)!
        while let rel = e.nextObject() as? String {
            items += 1
            var st = stat()
            guard lstat(path(rel), &st) == 0 else { continue }
            if st.st_mode & S_IFMT == S_IFDIR { continue }
            if st.st_nlink > 1 && st.st_mode & S_IFMT == S_IFREG {
                guard seen.insert(UInt64(st.st_ino)).inserted else { continue }
            }
            bytes += UInt64(st.st_blocks) * 512
        }
        return (bytes, items)
    }
}

/// Small node capacity so tests do not reserve the default 16 GB of address space each.
func testOptions() -> ScanOptions {
    var o = ScanOptions()
    o.nodeCapacity = 1 << 16
    return o
}

@MainActor
func runScan(_ path: String, options: ScanOptions = testOptions(), file: StaticString = #filePath, line: UInt = #line)
    throws -> (ScanSession, ScanResult)
{
    let s = try ScanSession(path: path, options: options)
    s.start()
    let deadline = Date().addingTimeInterval(30)
    while !s.drain().ended {
        if Date() > deadline { XCTFail("scan did not finish", file: file, line: line); s.stop(); break }
        usleep(500)
    }
    return (s, s.finalize())
}

/// Fresh bottom-up roll-up over visible nodes: (counted size, item count) per directory.
func freshRollUp(_ tree: FileTree) -> (size: [UInt64], items: [UInt32], logical: [UInt64]) {
    let n = tree.count
    var size = [UInt64](repeating: 0, count: n), items = [UInt32](repeating: 0, count: n)
    var logical = [UInt64](repeating: 0, count: n)
    var visible = [Bool](repeating: true, count: n)
    for i in 0 ..< n {
        visible[i] = !tree.isTombstoned(NodeID(i)) && (i == 0 || visible[Int(tree.parent[i])])
        if !tree.isDirectory(NodeID(i)) { size[i] = tree.size[i]; logical[i] = tree.countedLogical(i) }
    }
    var i = n - 1
    while i > 0 {
        if visible[i] {
            let p = Int(tree.parent[i])
            size[p] &+= size[i]
            logical[p] &+= logical[i]
            items[p] &+= items[i] + 1
        }
        i -= 1
    }
    return (size, items, logical)
}

func assertLiveRollUpMatchesFresh(_ tree: FileTree, file: StaticString = #filePath, line: UInt = #line) {
    let fresh = freshRollUp(tree)
    for i in 0 ..< tree.count where tree.isDirectory(NodeID(i)) && tree.isVisible(NodeID(i)) {
        XCTAssertEqual(tree.size[i], fresh.size[i], "size of \(tree.path(of: NodeID(i)))", file: file, line: line)
        XCTAssertEqual(tree.logicalSize[i], fresh.logical[i], "logical size of \(tree.path(of: NodeID(i)))", file: file, line: line)
        XCTAssertEqual(tree.itemCount[i], fresh.items[i], "items of \(tree.path(of: NodeID(i)))", file: file, line: line)
    }
}

/// Everything detach and reattach may touch, for exact round-trip comparisons.
struct TreeSnapshot: Equatable {
    var size: [UInt64]
    var logical: [UInt64]
    var items: [UInt32]
    var flags: [UInt16]
    var order: [UInt32]
    var extBytes: [UInt64]
    var extFiles: [UInt64]
    var owners: [NodeID]

    init(_ t: FileTree) {
        size = Array(t.size)
        logical = Array(t.logicalSize)
        items = Array(t.itemCount)
        flags = Array(t.flags)
        order = t.sizeOrder?.order ?? []
        extBytes = t.extensionStats?.bytes ?? []
        extFiles = t.extensionStats?.files ?? []
        owners = t.hardLinks.groups.map(\.owner)
    }
}

/// A lock-protected value that closures running on other threads may capture (`Mutex` itself
/// cannot be captured by an escaping closure).
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

extension Locked where T == Set<String> {
    /// Inserts and reports whether the element was new.
    func insert(_ s: String) -> Bool { withLock { $0.insert(s).inserted } }
}

/// A one-way flag for stopping a helper thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
    func set() { lock.lock(); on = true; lock.unlock() }
}

/// Compares two snapshots field by field and names the first differing entries.
func assertSnapshotsEqual(_ a: TreeSnapshot, _ b: TreeSnapshot, _ msg: String = "", file: StaticString = #filePath, line: UInt = #line) {
    func diff<T: Equatable>(_ name: String, _ x: [T], _ y: [T]) {
        guard x != y else { return }
        let first = zip(x, y).enumerated().filter { $0.element.0 != $0.element.1 }.prefix(4)
            .map { "[\($0.offset)] \($0.element.0) vs \($0.element.1)" }
        XCTFail("\(msg) \(name) differs (counts \(x.count), \(y.count)): \(first.joined(separator: ", "))", file: file, line: line)
    }
    diff("size", a.size, b.size)
    diff("logical", a.logical, b.logical)
    diff("items", a.items, b.items)
    diff("flags", a.flags, b.flags)
    diff("order", a.order, b.order)
    diff("extBytes", a.extBytes, b.extBytes)
    diff("extFiles", a.extFiles, b.extFiles)
    diff("owners", a.owners, b.owners)
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func increment() { lock.lock(); n += 1; lock.unlock() }
}
