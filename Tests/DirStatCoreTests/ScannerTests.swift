import Darwin
import XCTest
@testable import DirStatCore

/// Milestone 5: production scanner and store on real temporary trees. The fixture image tests
/// (clones, sparse, nested mount, exFAT) belong to Milestone 6.
@MainActor
final class ScannerTests: XCTestCase {
    func makeSample() -> TempTree {
        let t = TempTree()
        t.file("a/one.txt", bytes: 5_000)
        t.file("a/two.BIN", bytes: 70_000)
        t.file("a/deep/er/three.txt", bytes: 9_000)
        t.file("b/four.dat", bytes: 1)
        t.file("zz/orig.dat", bytes: 300_000)
        t.hardLink("zz/orig.dat", "b/link.dat")      // owner by path: b/link.dat
        t.hardLink("zz/orig.dat", "a/link2.dat")     // owner by path: a/link2.dat (smallest)
        t.symlink("a/one.txt", "c/to-file")
        t.symlink("../a", "c/to-dir")
        t.symlink("loop", "c/loop")
        t.dir("empty")
        t.file(".hidden", bytes: 10)
        return t
    }

    func testTotalsMatchGroundTruthAndSymlinksAreNotFollowed() throws {
        let t = makeSample()
        let truth = t.groundTruth()
        let (s, r) = try runScan(t.root)
        XCTAssertEqual(r.endReason, .completed)
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(r.totalAllocated, truth.bytes)
        XCTAssertEqual(r.itemCount, truth.items)
        XCTAssertEqual(r.hardLinkGroups, 1)
        let tree = s.tree
        let toDir = tree.node(atPath: t.path("c/to-dir"))!
        XCTAssertTrue(tree.nodeFlags(toDir).contains(.symlink))
        XCTAssertFalse(tree.isDirectory(toDir))
        XCTAssertEqual(tree.itemCount[Int(tree.node(atPath: t.path("c"))!)], 3)
        assertLiveRollUpMatchesFresh(tree)
        // Extensions: case folded, hidden file has none.
        let txt = tree.extensionTable.id(of: "txt")!
        XCTAssertEqual(tree.extensionStats!.files[Int(txt)], 2)
        XCTAssertNotNil(tree.extensionTable.id(of: "bin"))
        XCTAssertEqual(tree.ext[Int(tree.node(atPath: t.path(".hidden"))!)], 0)
        XCTAssertEqual(tree.sizeOrder!.order, SizeOrder(tree: tree).order)
    }

    func testHardLinkOwnerIsSmallestPathAndDetachMovesIt() throws {
        let t = makeSample()
        let (s, _) = try runScan(t.root)
        let tree = s.tree
        let a = tree.node(atPath: t.path("a/link2.dat"))!
        let b = tree.node(atPath: t.path("b/link.dat"))!
        let z = tree.node(atPath: t.path("zz/orig.dat"))!
        let info = tree.hardLinkInfo(a)!
        XCTAssertEqual(info.owner, a)
        XCTAssertEqual(info.seenLinks, 3)
        XCTAssertFalse(info.hasUnseenLinks)
        let alloc = info.allocated
        XCTAssertEqual(tree.size[Int(a)], alloc)
        XCTAssertEqual(tree.size[Int(b)], 0)
        XCTAssertEqual(tree.allocatedSize(b), alloc, "non-owners display the full size")
        XCTAssertTrue(tree.nodeFlags(a).contains(.hardLinkOwner))

        let before = TreeSnapshot(tree)
        let rootBefore = tree.size[0]
        let aDir = tree.node(atPath: t.path("a"))!
        let aDirOwnBytes = tree.size[Int(aDir)] - alloc
        let e = tree.detach(aDir)
        XCTAssertEqual(e.ownerChanges.count, 1)
        XCTAssertEqual(tree.hardLinkInfo(b)!.owner, b, "ownership moves to the smallest surviving path")
        XCTAssertEqual(tree.size[Int(b)], alloc)
        XCTAssertEqual(tree.size[0], rootBefore - aDirOwnBytes, "the shared bytes stay counted")
        XCTAssertEqual(tree.hardLinkInfo(b)!.visibleLinks, 2)
        assertLiveRollUpMatchesFresh(tree)

        // Detach the other survivors too: the last visible link keeps the bytes.
        let bDir = tree.node(atPath: t.path("b"))!
        tree.detach(bDir)
        XCTAssertEqual(tree.hardLinkInfo(z)!.owner, z)
        let zzDir = tree.node(atPath: t.path("zz"))!
        tree.detach(zzDir)
        XCTAssertEqual(tree.hardLinkInfo(z)!.visibleLinks, 0)
        assertLiveRollUpMatchesFresh(tree)

        tree.reattach(zzDir)
        tree.reattach(bDir)
        tree.reattach(aDir)
        XCTAssertEqual(TreeSnapshot(tree), before, "a detach and reattach round trip restores the exact state")
    }

    func testLiveRollUpAndDirectoryStatesAfterEveryMergeStep() throws {
        let t = makeSample()
        for i in 0 ..< 30 { t.file("many/d\(i)/f\(i).txt", bytes: 100 * (i + 1)) }
        let s = try ScanSession(path: t.root, options: testOptions())
        s.start()
        var steps = 0
        while true {
            let rep = s.drain(budget: 0)  // one batch per step
            steps += 1
            let tree = s.tree
            assertLiveRollUpMatchesFresh(tree)
            for i in 0 ..< tree.count where tree.isDirectory(NodeID(i)) {
                let id = NodeID(i)
                switch tree.directoryState(id)! {
                case .pending: XCTAssertEqual(tree.childCount[i], 0, "a pending folder has no children yet")
                case .listed: XCTAssertGreaterThan(tree.pendingDescendants(id), 0)
                case .complete: XCTAssertEqual(tree.pendingDescendants(id), 0)
                }
            }
            if rep.ended { break }
            XCTAssertLessThan(steps, 10_000)
            if rep.batches == 0 { usleep(200) }
        }
        XCTAssertTrue(s.tree.isScanComplete)
        XCTAssertEqual(s.tree.pendingDescendants(0), 0)
        let r = s.finalize()
        XCTAssertEqual(r.totalAllocated, t.groundTruth().bytes, "the root total does not shift at finalize")
    }

    func testInjectedFailuresAreClassified() throws {
        let t = makeSample()
        t.file("priv/x.txt", bytes: 100)
        t.file("perm/x.txt", bytes: 100)
        t.file("cloud/x.txt", bytes: 100)
        t.file("gone/x.txt", bytes: 100)
        t.file("io/x.txt", bytes: 100)
        var o = testOptions()
        o.openHook = { rel in
            switch rel {
            case "priv": return EPERM
            case "perm": return EACCES
            case "cloud": return EDEADLK
            case "gone": return ENOENT
            case "io": return EIO
            default: return 0
            }
        }
        let (s, r) = try runScan(t.root, options: o)
        let tree = s.tree
        XCTAssertEqual(r.inaccessiblePrivacy, 1)
        XCTAssertEqual(r.inaccessiblePermissions, 1)
        XCTAssertEqual(r.inaccessibleOther, 1)
        XCTAssertEqual(r.cloudOnlyFolders, 1)
        XCTAssertEqual(r.changedDuringScan, 1)
        XCTAssertTrue(r.isComplete, "inaccessible folders are never fatal")
        XCTAssertEqual(tree.inaccessibleCause(tree.node(atPath: t.path("priv"))!), .privacy)
        XCTAssertEqual(tree.inaccessibleCause(tree.node(atPath: t.path("perm"))!), .permissions)
        XCTAssertEqual(tree.inaccessibleCause(tree.node(atPath: t.path("io"))!), .other(EIO))
        let cloud = tree.node(atPath: t.path("cloud"))!
        XCTAssertTrue(tree.nodeFlags(cloud).contains(.dataless))
        XCTAssertNil(tree.inaccessibleCause(cloud), "cloud-only is not an error")
        XCTAssertEqual(tree.size[Int(cloud)], 0)
        XCTAssertEqual(tree.childCount[Int(cloud)], 0)
        XCTAssertEqual(tree.directoryState(cloud), .complete)
        XCTAssertNil(tree.node(atPath: t.path("gone")), "a vanished folder is not a node")
        XCTAssertFalse(tree.visibleChildren(0).contains { tree.name($0) == "gone" })
        assertLiveRollUpMatchesFresh(tree)
    }

    func testFolderSwappedForSymlinkOrFileIsVanishedNotFollowed() throws {
        let t = makeSample()
        t.file("swap-link/x.txt", bytes: 100)
        t.file("swap-file/x.txt", bytes: 100)
        let root = t.root
        var o = testOptions()
        o.openHook = { rel in
            // Runs on the worker right before the open: swap the folder out from under it.
            if rel == "swap-link" {
                try? FileManager.default.removeItem(atPath: root + "/swap-link")
                _ = Darwin.symlink(root + "/a", root + "/swap-link")
            } else if rel == "swap-file" {
                try? FileManager.default.removeItem(atPath: root + "/swap-file")
                FileManager.default.createFile(atPath: root + "/swap-file", contents: Data([1]))
            }
            return 0
        }
        let (s, r) = try runScan(t.root, options: o)
        XCTAssertEqual(r.changedDuringScan, 2)
        XCTAssertEqual(r.inaccessibleOther + r.inaccessiblePermissions + r.inaccessiblePrivacy, 0)
        XCTAssertNil(s.tree.node(atPath: t.path("swap-link")))
        XCTAssertNil(s.tree.node(atPath: t.path("swap-file")))
        XCTAssertNil(s.tree.node(atPath: t.path("swap-link/one.txt")), "the symlink was never followed")
        assertLiveRollUpMatchesFresh(s.tree)
    }

    func testRealPermissionDeniedFolder() throws {
        let t = makeSample()
        t.file("locked/secret.txt", bytes: 4_000)
        chmod(t.path("locked"), 0)
        let (s, r) = try runScan(t.root)
        XCTAssertEqual(r.inaccessiblePermissions, 1)
        XCTAssertEqual(s.tree.inaccessibleCause(s.tree.node(atPath: t.path("locked"))!), .permissions)
    }

    func testStopAbandonsAStuckWorkerAndMarksIncomplete() throws {
        let t = makeSample()
        t.file("stuck/inner/x.txt", bytes: 100)
        var o = testOptions()
        o.openHook = { rel in
            if rel == "stuck" { usleep(1_500_000) }  // a worker blocked in a system call
            return 0
        }
        let s = try ScanSession(path: t.root, options: o)
        s.start()
        // Wait until everything except the stuck folder has been merged.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            s.drain()
            if s.progress.directories >= 8 && s.progress.queuedBatches == 0 { break }
            usleep(1_000)
        }
        let t0 = Date()
        s.stop()
        let stopMs = Date().timeIntervalSince(t0) * 1000
        XCTAssertLessThan(stopMs, 200)
        guard case .ended(.stopped) = s.phase else { return XCTFail("phase \(s.phase)") }
        let r = s.finalize()
        XCTAssertEqual(r.abandonedWorkers, 1)
        XCTAssertFalse(r.isComplete)
        let stuck = s.tree.node(atPath: t.path("stuck"))!
        XCTAssertTrue(s.tree.nodeFlags(stuck).contains(.incomplete))
        XCTAssertTrue(s.tree.nodeFlags(0).contains(.containsIncomplete))
        XCTAssertNotNil(s.tree.sizeOrder, "a partial scan is finalized")
        let nodes = s.tree.count
        usleep(1_700_000)  // the stuck worker returns; its late result must be dropped
        XCTAssertEqual(s.tree.count, nodes)
    }

    func testBoundedQueueBlocksWorkersWhileDrainIsSlow() throws {
        let t = TempTree()
        for i in 0 ..< 60 { t.file("d\(i)/f.txt", bytes: 10) }
        var o = testOptions()
        o.queueCapacityEntries = 3
        o.queueCapacityBatches = 2
        let s = try ScanSession(path: t.root, options: o)
        s.start()
        var peak = 0
        while true {
            usleep(3_000)  // a deliberately slow main actor
            peak = max(peak, s.progress.queuedBatches)
            if s.drain(budget: 0).ended { break }
        }
        let r = s.finalize()
        XCTAssertTrue(r.isComplete)
        XCTAssertGreaterThan(r.merge.blockedPushes, 0)
        XCTAssertLessThanOrEqual(peak, 2)
        XCTAssertLessThanOrEqual(r.merge.peakBacklog, 61, "one root batch of 61 entries may exceed the bound alone")
    }

    func testRootHandling() throws {
        let t = makeSample()
        XCTAssertThrowsError(try ScanSession(path: t.path("a/one.txt"))) { e in
            XCTAssertEqual(e as? ScanRootError, .notADirectory(t.path("a/one.txt")))
        }
        XCTAssertThrowsError(try ScanSession(path: t.path("nothing-here"))) { e in
            XCTAssertEqual(e as? ScanRootError, .missing(t.path("nothing-here")))
        }
        XCTAssertThrowsError(try ScanSession(path: t.path("c/loop"))) { e in
            XCTAssertNotNil(e as? ScanRootError)
        }
        let (s, r) = try runScan(t.path("c/to-dir"))
        XCTAssertTrue(r.root.wasSymlink)
        XCTAssertEqual(r.root.path, t.path("a"))
        XCTAssertEqual(s.tree.rootPath, t.path("a"))
        XCTAssertNotNil(s.tree.node(atPath: t.path("a/deep/er/three.txt")))
        XCTAssertEqual(s.tree.path(of: s.tree.node(atPath: t.path("a/one.txt"))!), t.path("a/one.txt"))
    }

    /// A root that exists but refuses `lstat` is inaccessible (with its errno), not missing.
    func testRootThatRefusesLstatIsInaccessibleNotMissing() throws {
        try XCTSkipIf(geteuid() == 0, "root can look inside a chmod 000 folder")
        let t = TempTree()
        t.file("locked/inner/x.txt", bytes: 10)
        chmod(t.path("locked"), 0)
        defer { chmod(t.path("locked"), 0o755) }
        XCTAssertThrowsError(try ScanSession(path: t.path("locked/inner"))) { e in
            XCTAssertEqual(e as? ScanRootError, .inaccessible(t.path("locked/inner"), errno: EACCES))
        }
        XCTAssertThrowsError(try ScanRoot.resolve(t.path("locked/inner"))) { e in
            XCTAssertEqual(e as? ScanRootError, .inaccessible(t.path("locked/inner"), errno: EACCES))
        }
        // Genuinely absent paths, including a path through a file, are still missing.
        XCTAssertThrowsError(try ScanRoot.resolve(t.path("nothing"))) { e in
            XCTAssertEqual(e as? ScanRootError, .missing(t.path("nothing")))
        }
        t.file("plain.txt", bytes: 1)
        XCTAssertThrowsError(try ScanRoot.resolve(t.path("plain.txt/below"))) { e in
            XCTAssertEqual(e as? ScanRootError, .missing(t.path("plain.txt/below")))
        }
    }

    func testPackageIsScannedLikeAFolder() throws {
        let t = TempTree()
        t.file("Thing.app/Contents/MacOS/thing", bytes: 20_000)
        let (s, r) = try runScan(t.root)
        let app = s.tree.node(atPath: t.path("Thing.app"))!
        XCTAssertTrue(s.tree.nodeFlags(app).contains(.package))
        XCTAssertEqual(s.tree.itemCount[Int(app)], 3)
        XCTAssertEqual(r.totalAllocated, t.groundTruth().bytes)
    }

    func testSizeFallbackRoundsLogicalSizeAndFlagsTheResult() throws {
        let t = TempTree()
        t.file("x.bin", bytes: 1)
        t.file("y.bin", bytes: 5_000)
        var o = testOptions()
        o.ignoreAllocatedSize = true
        let (s, r) = try runScan(t.root, options: o)
        XCTAssertTrue(r.sizesApproximate)
        XCTAssertEqual(r.approximateFiles, 2)
        let bs = r.root.blockSize
        XCTAssertEqual(r.totalAllocated, bs + (5_000 + bs - 1) / bs * bs)
        XCTAssertTrue(s.tree.nodeFlags(s.tree.node(atPath: t.path("x.bin"))!).contains(.sizeApproximate))
    }

    func testPowerActivityIsHeldUntilFinalize() throws {
        let t = makeSample()
        let s = try ScanSession(path: t.root, options: testOptions())
        XCTAssertFalse(s.holdsActivity)
        s.start()
        XCTAssertTrue(s.holdsActivity)
        while !s.drain().ended { usleep(500) }
        XCTAssertTrue(s.holdsActivity)
        s.finalize()
        XCTAssertFalse(s.holdsActivity)
    }
}
