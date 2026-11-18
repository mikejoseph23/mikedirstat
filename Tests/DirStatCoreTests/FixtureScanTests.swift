import Darwin
import XCTest
@testable import DirStatCore

/// Milestone 6: the production scanner against the fixture image (P1-60). One test per fixture
/// case. The suite attaches its own private copy (never `/Volumes/MDSFixture`) and detaches it
/// in `tearDown()`. Expected numbers come from `make-fixtures.sh --expected`, `du` and `lstat`,
/// never from the scanner itself.
@MainActor
final class FixtureScanTests: XCTestCase {
    var mount = ""

    override func setUp() async throws {
        mount = try FixtureHost.shared.main()
    }

    nonisolated override class func tearDown() {
        FixtureHost.shared.detachAll()
    }

    // MARK: Helpers

    func scan(_ rel: String = "", options: ScanOptions = testOptions(), file: StaticString = #filePath, line: UInt = #line)
        throws -> (ScanSession, ScanResult)
    {
        try runScan(rel.isEmpty ? mount : mount + "/" + rel, options: options, file: file, line: line)
    }

    func id(_ s: ScanSession, _ rel: String, file: StaticString = #filePath, line: UInt = #line) throws -> NodeID {
        try XCTUnwrap(s.tree.node(atPath: mount + "/" + rel), "no node for \(rel)", file: file, line: line)
    }

    /// Scanned size of `rel` equals `lstat` (`st_blocks` x 512), the definition shared with `du`.
    func assertSizeMatchesLstat(_ s: ScanSession, _ rel: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let n = try id(s, rel, file: file, line: line)
        let want = try XCTUnwrap(allocatedBytes(ofPath: mount + "/" + rel), file: file, line: line)
        XCTAssertEqual(s.tree.size[Int(n)], want, "size of \(rel)", file: file, line: line)
    }

    // MARK: Whole volume

    /// P1-60: the root total equals the ground truth from `./scripts/make-fixtures.sh --expected`.
    func testVolumeTotalEqualsRecordedGroundTruth() throws {
        let truth = try FixtureGroundTruth()
        let (s, r) = try scan()
        XCTAssertEqual(r.endReason, .completed)
        XCTAssertTrue(r.isComplete, "an unreadable folder is never fatal")
        XCTAssertEqual(r.totalAllocated, truth.scannedVolumeBytes)
        for (name, kib) in truth.statKiB where name != "nested" {
            let n = try id(s, name)
            XCTAssertEqual(s.tree.size[Int(n)], UInt64(kib) * 1024, "case \(name)")
        }
        XCTAssertEqual(s.tree.size[Int(try id(s, "nested"))], 0, "the nested volume is not entered")
        XCTAssertFalse(r.sizesApproximate, "APFS reports allocated sizes")
        XCTAssertEqual(r.changedDuringScan, 0)
        XCTAssertNotNil(s.tree.sizeOrder, "the result is finalized")
        assertLiveRollUpMatchesFresh(s.tree)
        XCTAssertEqual(s.tree.sizeOrder!.order, SizeOrder(tree: s.tree).order)
    }

    // MARK: Cases

    func testPlainFilesAndEmptyFile() throws {
        let (s, r) = try scan("plain")
        XCTAssertEqual(r.totalAllocated, UInt64(try FixtureGroundTruth().statKiB["plain"]!) * 1024)
        for f in ["a-1000000.bin", "b-4096.bin", "c-1.txt", "zero-0.bin"] { try assertSizeMatchesLstat(s, "plain/" + f) }
        XCTAssertEqual(s.tree.size[Int(try id(s, "plain/zero-0.bin"))], 0)
        XCTAssertEqual(s.tree.logicalSize[Int(try id(s, "plain/a-1000000.bin"))], 1_000_000)
    }

    /// Sparse file: allocated size (about 1 MiB), not its 100 MiB logical size.
    func testSparseFileCountsAllocatedBytes() throws {
        let (s, r) = try scan("sparse")
        let n = try id(s, "sparse/sparse.bin")
        XCTAssertEqual(s.tree.logicalSize[Int(n)], 100 * 1_048_576)
        XCTAssertEqual(s.tree.size[Int(n)], 1_048_576)
        try assertSizeMatchesLstat(s, "sparse/sparse.bin")
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/sparse")!) * 1024)
        XCTAssertFalse(s.tree.nodeFlags(n).contains(.sizeApproximate))
    }

    /// Clone policy (a): clones, and a clone with private blocks, are counted at plain allocated
    /// size (equal to `du`) and flagged as clones.
    func testCloneFamilyAndModifiedCloneAreCountedAtPlainSizeAndFlagged() throws {
        let (s, r) = try scan("clones")
        let names = ["orig.bin", "clone1.bin", "clone2.bin", "modified-clone.bin"]
        for f in names {
            let n = try id(s, "clones/" + f)
            XCTAssertEqual(s.tree.size[Int(n)], 8 * 1_048_576, f)
            try assertSizeMatchesLstat(s, "clones/" + f)
            XCTAssertTrue(s.tree.nodeFlags(n).contains(.clone), "\(f) is flagged as a clone")
        }
        XCTAssertEqual(r.totalAllocated, 4 * 8 * 1_048_576)
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/clones")!) * 1024, "equal to du, shared blocks counted per file")
    }

    /// Each hard link group counted once, with a stable owner (smallest path), whatever the
    /// worker count and scan order.
    func testHardLinkGroupsAreCountedOnceWithAStableOwner() throws {
        var ownersSeen = Set<[String]>()
        for workers in [1, 2, 8, 2] {
            var o = testOptions()
            o.workerCount = workers
            let (s, r) = try scan("hardlinks", options: o)
            let t = s.tree
            XCTAssertEqual(r.hardLinkGroups, 2, "workers \(workers)")
            XCTAssertEqual(r.hardLinkGroupsWithUnseenLinks, 0)
            XCTAssertEqual(r.totalAllocated, (2 + 3) * 1_048_576, "each group once")
            XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/hardlinks")!) * 1024)
            let owners = ["two/a.bin", "three/b.bin"]
            let others = ["x/a-link.bin", "y/b-link1.bin", "z/b-link2.bin"]
            for p in owners {
                let n = try id(s, "hardlinks/" + p)
                XCTAssertTrue(t.nodeFlags(n).contains(.hardLinkOwner), "\(p) owns its group (workers \(workers))")
                XCTAssertGreaterThan(t.size[Int(n)], 0)
            }
            for p in others {
                let n = try id(s, "hardlinks/" + p)
                XCTAssertFalse(t.nodeFlags(n).contains(.hardLinkOwner))
                XCTAssertEqual(t.size[Int(n)], 0)
                XCTAssertEqual(t.allocatedSize(n), t.hardLinks.groups[t.hardLinks.group(of: n)!].allocated, "non-owners display the full size")
            }
            ownersSeen.insert(t.hardLinks.groups.map { t.path(of: $0.owner) }.sorted())
        }
        XCTAssertEqual(ownersSeen.count, 1, "the owner never depends on scan order or worker count")
    }

    /// Symlinks are recorded and never followed; loops cannot hang the scan.
    func testSymlinksToFileToDirectoryAndLoopsAreNotFollowed() throws {
        let (s, r) = try scan("symlinks")
        let t = s.tree
        XCTAssertEqual(r.endReason, .completed)
        XCTAssertLessThan(r.scanSeconds, 5, "a symlink loop must not hang the scan")
        for f in ["link-to-file", "link-to-dir", "loopdir/up", "loop-a", "loop-b", "dangling"] {
            let n = try id(s, "symlinks/" + f)
            XCTAssertTrue(t.nodeFlags(n).contains(.symlink), f)
            XCTAssertFalse(t.isDirectory(n), "\(f) is not a directory, even if it points at one")
            XCTAssertEqual(t.childCount[Int(n)], 0, f)
            XCTAssertEqual(t.size[Int(n)], allocatedBytes(ofPath: mount + "/symlinks/" + f), f)
        }
        // The target is counted once, through its own path only.
        XCTAssertNil(t.node(atPath: mount + "/symlinks/link-to-dir/a-1000000.bin"))
        XCTAssertNil(t.node(atPath: mount + "/symlinks/loopdir/up/target.bin"))
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/symlinks")!) * 1024)
        XCTAssertEqual(r.itemCount, 8, "target.bin, 5 symlinks, loopdir, loopdir/up")
        XCTAssertEqual(t.extensionStats!.totalFiles, 1, "symlinks are excluded from extension statistics")
    }

    func testCompressedFileCountsOnDiskSize() throws {
        let (s, r) = try scan("compressed")
        let n = try id(s, "compressed/compressed.txt")
        XCTAssertEqual(s.tree.logicalSize[Int(n)], 4 * 1_048_576)
        try assertSizeMatchesLstat(s, "compressed/compressed.txt")
        XCTAssertLessThan(s.tree.size[Int(n)], 1_048_576, "HFS+/APFS compression: far below the logical size")
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/compressed")!) * 1024)
    }

    func testExtendedAttributeMatchesDu() throws {
        let (s, r) = try scan("xattr")
        try assertSizeMatchesLstat(s, "xattr/with-xattr.bin")
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/xattr")!) * 1024)
        XCTAssertEqual(r.totalAllocated, UInt64(try FixtureGroundTruth().statKiB["xattr"]!) * 1024)
    }

    func testResourceForkIsCounted() throws {
        let (s, r) = try scan("rsrc")
        let n = try id(s, "rsrc/with-rsrc.bin")
        try assertSizeMatchesLstat(s, "rsrc/with-rsrc.bin")
        XCTAssertGreaterThan(s.tree.size[Int(n)], 512 * 1024, "the 512 KiB fork is part of the allocation")
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/rsrc")!) * 1024)
    }

    func testEmptyDirectoryIsCompleteAndSizeless() throws {
        let (s, r) = try scan("empty")
        let t = s.tree
        let n = try id(s, "empty/empty-dir")
        XCTAssertTrue(t.isDirectory(n))
        XCTAssertEqual(t.childCount[Int(n)], 0)
        XCTAssertEqual(t.directoryState(n), .complete)
        XCTAssertEqual(t.size[Int(n)], 0)
        XCTAssertEqual(t.itemCount[Int(n)], 0)
        XCTAssertFalse(t.nodeFlags(n).contains(.inaccessible))
        XCTAssertEqual(r.itemCount, 1)
        XCTAssertEqual(r.totalAllocated, 0)
    }

    /// 25 levels of 50 character names: the absolute path is far beyond `PATH_MAX`.
    func testDeepPathBeyondPathMaxIsScannedAndReconstructed() throws {
        let (s, r) = try scan("deep")
        let t = s.tree
        XCTAssertEqual(r.endReason, .completed)
        XCTAssertEqual(r.inaccessibleOther + r.inaccessiblePermissions + r.inaccessiblePrivacy, 0, "no ENAMETOOLONG")
        XCTAssertEqual(r.itemCount, 26, "25 folders and bottom.bin")
        XCTAssertEqual(r.totalAllocated, UInt64(try FixtureGroundTruth().statKiB["deep"]!) * 1024)
        var cur: NodeID = 0
        var depth = 0
        while let next = t.visibleChildren(cur).first(where: { t.isDirectory($0) }) { cur = next; depth += 1 }
        XCTAssertEqual(depth, 25)
        let bottom = try XCTUnwrap(t.visibleChildren(cur).first)
        XCTAssertEqual(t.name(bottom), "bottom.bin")
        XCTAssertEqual(t.size[Int(bottom)], 102_400, "100 KiB of data")
        let path = t.path(of: bottom)
        XCTAssertGreaterThan(path.utf8.count, Int(PATH_MAX), "the path is longer than PATH_MAX")
        XCTAssertEqual(t.node(atPath: path), bottom)
        XCTAssertEqual(t.pathBytes(of: bottom).count, path.utf8.count)
    }

    /// `chmod 000` folder: flagged EACCES, counted, never fatal. Skipped as root.
    func testUnreadableDirectoryIsFlaggedEACCESAndNotFatal() throws {
        try XCTSkipIf(geteuid() == 0, "running as root: the chmod 000 case does not apply")
        let (s, r) = try scan("unreadable")
        let n = try id(s, "unreadable/locked")
        XCTAssertTrue(s.tree.nodeFlags(n).contains(.inaccessible))
        XCTAssertEqual(s.tree.inaccessibleCause(n), .permissions)
        XCTAssertEqual(r.inaccessiblePermissions, 1)
        XCTAssertEqual(r.inaccessiblePrivacy, 0)
        XCTAssertEqual(r.endReason, .completed)
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(s.tree.size[Int(n)], 0)
        XCTAssertEqual(s.tree.directoryState(n), .complete)
        XCTAssertNil(s.tree.node(atPath: mount + "/unreadable/locked/secret.bin"))
    }

    /// Unicode names round-trip byte for byte (NFD and NFC kept apart, emoji, RTL, newline,
    /// zero-width joiner, a 255 byte name) and resolve back through their paths.
    func testUnicodeNamesRoundTrip() throws {
        let (s, r) = try scan("unicode")
        let t = s.tree
        XCTAssertEqual(r.totalAllocated, UInt64(duKiB(mount + "/unicode")!) * 1024)
        var disk: Set<[UInt8]> = []
        var seen: Set<[UInt8]> = []
        func collect(onDisk dir: String, node: NodeID) {
            for name in rawEntryNames(dir) {
                disk.insert(name)
                let full = dir + "/" + String(decoding: name, as: UTF8.self)
                var st = stat()
                if lstat(full, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
                    if let c = t.visibleChildren(node).first(where: { Array(t.nameBytes($0)) == name }) { collect(onDisk: full, node: c) }
                }
            }
            for c in t.visibleChildren(node) { seen.insert(Array(t.nameBytes(c))) }
        }
        collect(onDisk: mount + "/unicode", node: try id(s, "unicode"))
        XCTAssertEqual(seen, disk, "every name the file system lists is in the tree, byte for byte")
        let utf8 = { (s: String) in Array(s.utf8) }
        let expected: [[UInt8]] = [
            [0x63, 0x61, 0x66, 0x65, 0xCC, 0x81] + utf8("-nfd.txt"),  // NFD: e + combining acute
            utf8("na\u{ef}ve-nfc.txt"),                                // NFC: precomposed
            utf8("\u{1F4C1} emoji folder"), utf8("\u{05E9}\u{05DC}\u{05D5}\u{05DD}-rtl.txt"),
            utf8("line\nbreak.txt"), utf8(" leading-space.txt"), utf8("-leading-dash.txt"),
            utf8("zwj-\u{200D}-joiner.txt"), utf8("\u{6F22}\u{5B57}\u{304B}\u{306A}\u{30AB}\u{30CA}.txt"),
            Array(repeating: 0, count: 0) + (0 ..< 85).flatMap { _ in [0xE4, 0xB8, 0xAD] },  // 85 x "中" = 255 bytes
        ]
        for name in expected { XCTAssertTrue(seen.contains(name), "missing \(name)") }
        XCTAssertTrue(seen.contains(where: { $0.count == 255 }))
        XCTAssertNotNil(t.node(atPath: mount + "/unicode/\u{1F4C1} emoji folder/\u{1F44D}\u{1F3FD}.txt"))
        // Every node resolves back through its own path, and the path exists on disk.
        for i in 1 ..< t.count {
            let n = NodeID(i)
            let p = t.path(of: n)
            XCTAssertEqual(t.node(atPath: p), n, p)
            XCTAssertEqual(access(p, F_OK), 0, "\(p) exists")
        }
    }

    // MARK: Nested mount and exFAT (P1-38, P1-39)

    /// The nested volume appears as a flagged, zero size node and is never entered.
    func testNestedMountIsAFlaggedZeroSizeNodeAndNeverEntered() throws {
        let (s, r) = try scan("nested")
        let t = s.tree
        let n = try id(s, "nested/mnt")
        let f = t.nodeFlags(n)
        XCTAssertTrue(f.contains(.mountPoint))
        XCTAssertTrue(f.contains(.directory))
        XCTAssertEqual(t.size[Int(n)], 0)
        XCTAssertEqual(t.childCount[Int(n)], 0)
        XCTAssertEqual(t.directoryState(n), .complete, "not expandable, not pending")
        XCTAssertNil(t.node(atPath: mount + "/nested/mnt/inside-nested-5MiB.bin"))
        XCTAssertEqual(r.otherVolumes, 1)
        XCTAssertEqual(r.totalAllocated, 0)
        XCTAssertTrue(r.isComplete)
        // The mounted volume is scanned normally when it is itself the root.
        let (inner, ir) = try runScan(mount + "/nested/mnt")
        XCTAssertEqual(ir.otherVolumes, 0)
        XCTAssertEqual(ir.totalAllocated, 5 * 1_048_576)
        XCTAssertNotNil(inner.tree.node(atPath: mount + "/nested/mnt/inside-nested-5MiB.bin"))
    }
}

/// exFAT image (P1-38). exFAT still reports allocated sizes (Milestone 4/5 finding), so a plain
/// scan must match `lstat` with no approximate flag; the logical size fallback is exercised on
/// the same volume with `ScanOptions.ignoreAllocatedSize`.
@MainActor
final class ExFATFixtureTests: XCTestCase {
    var mount = ""

    override func setUp() async throws {
        mount = try FixtureHost.shared.exFAT()
    }

    nonisolated override class func tearDown() {
        FixtureHost.shared.detachAll()
    }

    static let files = ["one-byte.bin", "thousand.bin", "hundred-k.bin", "sub/three-m.bin", "sub/empty.bin"]

    func testExFATSizesMatchLstatWithoutApproximateFlag() throws {
        let (s, r) = try runScan(mount)
        XCTAssertEqual(r.root.fileSystemType, "exfat")
        XCTAssertFalse(r.sizesApproximate)
        XCTAssertEqual(r.approximateFiles, 0)
        for f in ExFATFixtureTests.files {
            let n = try XCTUnwrap(s.tree.node(atPath: mount + "/" + f), f)
            XCTAssertEqual(s.tree.size[Int(n)], allocatedBytes(ofPath: mount + "/" + f), f)
            XCTAssertFalse(s.tree.nodeFlags(n).contains(.sizeApproximate), f)
        }
        XCTAssertEqual(s.tree.logicalSize[Int(try XCTUnwrap(s.tree.node(atPath: mount + "/sub/three-m.bin")))], 3_000_000)
    }

    func testExFATFallsBackToRoundedLogicalSizeAndFlagsTheResult() throws {
        var o = testOptions()
        o.ignoreAllocatedSize = true
        let (s, r) = try runScan(mount, options: o)
        XCTAssertTrue(r.sizesApproximate, "the result carries the approximate flag")
        XCTAssertGreaterThanOrEqual(r.approximateFiles, ExFATFixtureTests.files.count)
        let bs = r.root.blockSize
        var total: UInt64 = 0
        for f in ExFATFixtureTests.files {
            let n = try XCTUnwrap(s.tree.node(atPath: mount + "/" + f), f)
            let logical = s.tree.logicalSize[Int(n)]
            let want = (logical + bs - 1) / bs * bs
            XCTAssertEqual(s.tree.size[Int(n)], want, "\(f): logical \(logical) rounded up to \(bs)")
            XCTAssertTrue(s.tree.nodeFlags(n).contains(.sizeApproximate), f)
            total += want
        }
        XCTAssertEqual(s.tree.logicalSize[Int(try XCTUnwrap(s.tree.node(atPath: mount + "/hundred-k.bin")))], 100_000)
        let sub = try XCTUnwrap(s.tree.node(atPath: mount + "/sub"))
        XCTAssertEqual(s.tree.size[Int(sub)], (3_000_000 + bs - 1) / bs * bs, "empty.bin adds nothing")
        XCTAssertGreaterThanOrEqual(r.totalAllocated, total, "the volume's own folders may add more, never less")
    }
}
