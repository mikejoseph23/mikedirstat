import Darwin
import Dispatch
import Foundation
import Synchronization
import XCTest
@testable import DirStatCore

/// Open descriptors of this process (the cancellation check measures these, not threads).
func openDescriptorCount() -> Int {
    var n = 0
    for fd in 0 ..< Int32(getdtablesize()) where fcntl(fd, F_GETFD) != -1 { n += 1 }
    return n
}

/// A large real directory tree of empty files: `top` folders, each with `mid` subfolders, each
/// with `files` empty files. Node count: top * (1 + mid * (1 + files)) + 1.
struct BigTreeShape {
    var top = 100, mid = 100, files = 99
    var nodes: Int { top * (1 + mid * (1 + files)) + 1 }
}

/// A cached million node tree under `build/test-trees` (git-ignored). Creating a million files
/// takes minutes and deleting them as long, so it is built once with `clonefile` (one template
/// folder cloned `top` times, about 15 s) and reused by every later run. It is only ever read.
enum BigTree {
    static func ensure(_ shape: BigTreeShape = BigTreeShape()) throws -> String {
        let base = FixtureHost.repoRoot + "/build/test-trees"
        let dir = base + "/big-\(shape.top)x\(shape.mid)x\(shape.files)"
        let fm = FileManager.default
        if fm.fileExists(atPath: dir) { return dir }
        let partial = dir + ".partial"
        try? fm.removeItem(atPath: partial)
        try fm.createDirectory(atPath: partial, withIntermediateDirectories: true)
        let template = partial + "/t0"
        mkdir(template, 0o755)
        for m in 0 ..< shape.mid {
            let d = template + "/m\(m)"
            mkdir(d, 0o755)
            for f in 0 ..< shape.files {
                let fd = open(d + "/f\(f)", O_CREAT | O_WRONLY, 0o644)
                if fd >= 0 { close(fd) }
            }
        }
        let failed = Counter()
        DispatchQueue.concurrentPerform(iterations: shape.top - 1) { i in
            if clonefile(template, partial + "/t\(i + 1)", 0) != 0 { failed.increment() }
        }
        if failed.value > 0 {
            try? fm.removeItem(atPath: partial)
            throw XCTSkip("cannot clone a large tree on this volume (clonefile failed \(failed.value) times)")
        }
        try fm.moveItem(atPath: partial, toPath: dir)
        return dir
    }
}

/// Process physical footprint in bytes.
func physFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
}

/// Milestone 6: scanner behavior that needs a real, changing, or very large directory tree.
@MainActor
final class ScannerBehaviorTests: XCTestCase {
    // MARK: Cloud-only folders (P1-46)

    /// A real dataless folder cannot be built in a fixture, so the listing failure is injected.
    /// The folder becomes a flagged, zero size, non-expandable node, and is not an error.
    func testCloudOnlyFolderFromInjectedListingFailure() throws {
        let t = TempTree()
        t.file("keep/a.bin", bytes: 9_000)
        t.file("cloud/inner/deeper/x.bin", bytes: 50_000)
        t.file("cloud/y.bin", bytes: 50_000)
        t.file("zz/b.bin", bytes: 1)
        var o = testOptions()
        o.listHook = { rel in rel == "cloud" ? EDEADLK : 0 }
        let (s, r) = try runScan(t.root, options: o)
        let tree = s.tree
        let cloud = try XCTUnwrap(tree.node(atPath: t.path("cloud")))
        XCTAssertTrue(tree.nodeFlags(cloud).contains(.dataless))
        XCTAssertTrue(tree.isDirectory(cloud))
        XCTAssertEqual(tree.size[Int(cloud)], 0)
        XCTAssertEqual(tree.childCount[Int(cloud)], 0, "non-expandable: the listing was discarded whole")
        XCTAssertNil(tree.node(atPath: t.path("cloud/y.bin")))
        XCTAssertNil(tree.node(atPath: t.path("cloud/inner")))
        XCTAssertEqual(tree.directoryState(cloud), .complete)
        XCTAssertNil(tree.inaccessibleCause(cloud), "cloud-only is not an error")
        XCTAssertEqual(r.cloudOnlyFolders, 1)
        XCTAssertEqual(r.inaccessiblePrivacy + r.inaccessiblePermissions + r.inaccessibleOther, 0)
        XCTAssertTrue(r.isComplete)
        XCTAssertFalse(tree.nodeFlags(0).contains(.containsIncomplete))
        XCTAssertEqual(r.totalAllocated, t.groundTruth().bytes - allocatedBytes(ofPath: t.path("cloud/y.bin"))!
            - allocatedBytes(ofPath: t.path("cloud/inner/deeper/x.bin"))!)
        assertLiveRollUpMatchesFresh(tree)
    }

    /// A listing that fails part way never leaves a folder with only some of its children.
    func testFailedListingIsDiscardedWholeAndClassified() throws {
        let t = TempTree()
        for i in 0 ..< 50 { t.file("sick/f\(i).bin", bytes: 100) }
        t.file("sick/sub/g.bin", bytes: 100)
        t.file("ok/h.bin", bytes: 100)
        var o = testOptions()
        o.listHook = { rel in rel == "sick" ? EIO : 0 }
        let (s, r) = try runScan(t.root, options: o)
        let sick = try XCTUnwrap(s.tree.node(atPath: t.path("sick")))
        XCTAssertEqual(s.tree.inaccessibleCause(sick), .other(EIO))
        XCTAssertEqual(s.tree.childCount[Int(sick)], 0)
        XCTAssertNil(s.tree.node(atPath: t.path("sick/sub")))
        XCTAssertEqual(r.inaccessibleOther, 1)
        XCTAssertTrue(r.isComplete)
        XCTAssertNotNil(s.tree.node(atPath: t.path("ok/h.bin")))
    }

    // MARK: Churn (P1-48)

    /// Entries deleted, moved and replaced while the scan runs: vanished entries are dropped and
    /// counted as changed, never as inaccessible; a folder swapped for a symlink is not followed;
    /// a folder replaced by another folder is simply scanned as it is found.
    func testChurnDuringScanDropsVanishedEntriesAndNeverFollowsSwappedSymlinks() throws {
        let t = TempTree()
        for d in ["a", "b", "c", "d", "e", "f"] {
            t.file("\(d)/sub/x.bin", bytes: 4_000)
            t.file("\(d)/sub/deeper/y.bin", bytes: 4_000)
            t.file("\(d)/keep.bin", bytes: 4_000)
        }
        for i in 0 ..< 40 { t.file("bulk/d\(i)/f.bin", bytes: 100) }
        let root = t.root
        let done = Locked(Set<String>())
        var o = testOptions()
        o.openHook = { rel in
            func once(_ k: String) -> Bool { done.insert(k) }
            switch rel {
            case "a/sub":  // replaced by a regular file
                if once(rel) { try? FileManager.default.removeItem(atPath: root + "/a/sub"); FileManager.default.createFile(atPath: root + "/a/sub", contents: Data([1])) }
            case "b/sub":  // swapped for a symlink to a sibling tree
                if once(rel) { try? FileManager.default.removeItem(atPath: root + "/b/sub"); _ = Darwin.symlink(root + "/c", root + "/b/sub") }
            case "c/sub":  // deleted
                if once(rel) { try? FileManager.default.removeItem(atPath: root + "/c/sub") }
            case "d":      // the whole folder moves away
                if once(rel) { try? FileManager.default.moveItem(atPath: root + "/d", toPath: root + "/d-moved") }
            case "e/sub":  // deleted and replaced by a new folder with different content
                if once(rel) {
                    try? FileManager.default.removeItem(atPath: root + "/e/sub")
                    try? FileManager.default.createDirectory(atPath: root + "/e/sub", withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: root + "/e/sub/new.bin", contents: Data(count: 8_000))
                }
            default: break
            }
            return 0
        }
        let (s, r) = try runScan(t.root, options: o)
        let tree = s.tree
        XCTAssertEqual(r.endReason, .completed)
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(r.changedDuringScan, 4, "a/sub, b/sub, c/sub and d vanished")
        XCTAssertEqual(r.inaccessiblePrivacy + r.inaccessiblePermissions + r.inaccessibleOther, 0, "vanished is never inaccessible")
        for gone in ["a/sub", "b/sub", "c/sub", "d", "d/keep.bin", "d/sub/x.bin", "b/sub/x.bin", "b/sub/keep.bin"] {
            XCTAssertNil(tree.node(atPath: t.path(gone)), "\(gone) is dropped")
        }
        XCTAssertEqual(tree.tombstoneCount, 4)
        XCTAssertNotNil(tree.node(atPath: t.path("e/sub/new.bin")), "the replacement folder is scanned")
        XCTAssertNil(tree.node(atPath: t.path("e/sub/x.bin")))
        XCTAssertNotNil(tree.node(atPath: t.path("c/keep.bin")))
        XCTAssertNotNil(tree.node(atPath: t.path("f/sub/deeper/y.bin")))
        // The roll-up equals a fresh one that skips the dropped folders, and counts no dropped item.
        assertLiveRollUpMatchesFresh(tree)
        let visible = (0 ..< tree.count).filter { tree.isVisible(NodeID($0)) }.count - 1
        XCTAssertEqual(Int(tree.itemCount[0]), visible)
        XCTAssertEqual(tree.sizeOrder!.order, SizeOrder(tree: tree).order)
    }

    /// Files appearing and disappearing in a folder while it and its neighbours are scanned:
    /// the scan always completes, nothing is flagged inaccessible, and the totals stay consistent.
    func testConcurrentFileChurnKeepsTheScanConsistent() throws {
        let t = TempTree()
        for i in 0 ..< 60 { t.file("stable/d\(i)/f.bin", bytes: 1_000) }
        for i in 0 ..< 3_000 { t.file("churn/f\(i).tmp", bytes: 0) }
        let root = t.root
        let stop = Flag()
        let churner = Thread {
            var i = 0
            while !stop.isSet {
                unlink(root + "/churn/f\(i % 3_000).tmp")
                let fd = open(root + "/churn/n\(i).tmp", O_CREAT | O_WRONLY, 0o644)
                if fd >= 0 { close(fd) }
                if i % 7 == 0 { unlink(root + "/churn/n\(i / 2).tmp") }
                mkdir(root + "/churn/dir\(i % 50)", 0o755)
                rmdir(root + "/churn/dir\((i + 25) % 50)")
                i += 1
            }
        }
        churner.start()
        defer { stop.set() }
        var rounds = 0
        while rounds < 5 {
            rounds += 1
            let (s, r) = try runScan(t.root)
            XCTAssertEqual(r.endReason, .completed)
            XCTAssertEqual(r.inaccessiblePrivacy + r.inaccessiblePermissions + r.inaccessibleOther, 0, "round \(rounds)")
            XCTAssertNotNil(s.tree.node(atPath: t.path("stable/d59/f.bin")))
            XCTAssertEqual(s.tree.size[Int(s.tree.node(atPath: t.path("stable"))!)], 60 * allocatedBytes(ofPath: t.path("stable/d0/f.bin"))!)
            assertLiveRollUpMatchesFresh(s.tree)
        }
    }

    // MARK: Cancellation on a 1M node tree (P1-08, P1-34)

    /// Cancel mid-scan: `stop()` returns within 200 ms, judged on the returned state and on open
    /// descriptors (not thread count); the partial result is flagged and finalized.
    func testCancelMidScanOnAMillionNodeTree() throws {
        let shape = BigTreeShape()
        XCTAssertGreaterThanOrEqual(shape.nodes, 1_000_000)
        let bigRoot = try BigTree.ensure(shape)
        let fdBaseline = openDescriptorCount()
        var o = testOptions()
        o.nodeCapacity = 1 << 21
        let s = try ScanSession(path: bigRoot, options: o)
        s.start()
        let deadline = Date().addingTimeInterval(60)
        while s.tree.count < 150_000 && !s.drain().ended {
            XCTAssertLessThan(Date(), deadline)
            usleep(300)
        }
        XCTAssertFalse(s.hasEnded, "the scan must still be running when it is cancelled")
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        s.stop()
        let ms = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6
        XCTAssertLessThan(ms, 200, "stop() took \(ms) ms")
        // On the returned state ...
        guard case .ended(.stopped) = s.phase else { return XCTFail("phase \(s.phase)") }
        // ... and on open descriptors, not on thread count.
        XCTAssertEqual(openDescriptorCount(), fdBaseline, "no descriptor survives stop()")

        let r = s.finalize()
        XCTAssertEqual(r.endReason, .stopped)
        XCTAssertFalse(r.isComplete)
        XCTAssertGreaterThan(r.incompleteFolders, 0)
        XCTAssertEqual(r.abandonedWorkers, 0)
        let tree = s.tree
        XCTAssertTrue(tree.isFinalized)
        XCTAssertNotNil(tree.sizeOrder, "a partial result is finalized")
        XCTAssertNotNil(tree.extensionStats)
        XCTAssertLessThan(tree.count, shape.nodes, "the scan really was partial")
        XCTAssertTrue(tree.nodeFlags(0).contains(.containsIncomplete))
        // Flags: every folder never listed is incomplete; every ancestor of one contains it;
        // a folder that is complete has nothing incomplete below it.
        var incomplete = 0
        for i in 0 ..< tree.count where tree.isDirectory(NodeID(i)) {
            let f = tree.nodeFlags(NodeID(i))
            if f.contains(.incomplete) {
                incomplete += 1
                XCTAssertFalse(f.contains(.listed), "an incomplete folder was never listed")
                var p = tree.parent[i]
                while p != FileTree.noParent {
                    XCTAssertTrue(tree.nodeFlags(p).contains(.containsIncomplete))
                    p = tree.parent[Int(p)]
                }
            } else if !f.contains(.listed) {
                XCTFail("a pending folder was left unflagged: \(tree.path(of: NodeID(i)))")
            }
            if f.contains(.complete) { XCTAssertFalse(f.contains(.containsIncomplete)) }
        }
        XCTAssertEqual(incomplete, r.incompleteFolders)
        assertLiveRollUpMatchesFresh(tree)
        XCTAssertEqual(openDescriptorCount(), fdBaseline)
    }

    /// A blocked worker is abandoned and its late result is dropped (the same scenario as in
    /// `ScannerTests`, here with the descriptor check and several workers blocked at once).
    func testSeveralBlockedWorkersAreAbandonedAndLateResultsAreDropped() throws {
        let t = TempTree()
        for i in 0 ..< 4 { t.file("stuck\(i)/inner/x.txt", bytes: 100) }
        for i in 0 ..< 20 { t.file("fine\(i)/f.txt", bytes: 100) }
        let fdBaseline = openDescriptorCount()
        var o = testOptions()
        o.workerCount = 8
        o.openHook = { rel in
            if rel.hasPrefix("stuck"), !rel.contains("/") { usleep(1_200_000) }
            return 0
        }
        let s = try ScanSession(path: t.root, options: o)
        s.start()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            s.drain()
            if s.progress.directories >= 21 { break }
            usleep(1_000)
        }
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        s.stop()
        XCTAssertLessThan(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6, 200)
        let r = s.finalize()
        XCTAssertEqual(r.abandonedWorkers, 4)
        XCTAssertEqual(r.endReason, .stopped)
        XCTAssertEqual(r.incompleteFolders, 4)
        for i in 0 ..< 4 {
            let n = try XCTUnwrap(s.tree.node(atPath: t.path("stuck\(i)")))
            XCTAssertTrue(s.tree.nodeFlags(n).contains(.incomplete))
            XCTAssertEqual(s.tree.childCount[Int(n)], 0)
        }
        let count = s.tree.count, total = s.tree.size[0]
        usleep(1_500_000)  // the stuck workers return and try to hand in their listings
        XCTAssertEqual(s.tree.count, count)
        XCTAssertEqual(s.tree.size[0], total)
        XCTAssertEqual(openDescriptorCount(), fdBaseline, "late workers close what they opened")
    }

    // MARK: Bounded queue (P2-03)

    /// With a deliberately slow drain the workers block: the queue never exceeds its bounds, the
    /// workers stop producing, and nothing is lost.
    func testSlowDrainBlocksWorkersAndKeepsTheQueueBounded() throws {
        let t = TempTree()
        for i in 0 ..< 300 { for j in 0 ..< 12 { t.file("d\(i)/f\(j).bin", bytes: 10) } }
        var o = testOptions()
        o.workerCount = 4
        o.queueCapacityBatches = 4
        o.queueCapacityEntries = 60
        let s = try ScanSession(path: t.root, options: o)
        s.start()
        usleep(400_000)  // nobody drains: the queue fills and the workers block
        let listedWhileBlocked = s.progress.directories
        XCTAssertLessThanOrEqual(s.progress.queuedBatches, 4)
        usleep(300_000)
        XCTAssertEqual(s.progress.directories, listedWhileBlocked, "blocked workers produce nothing more")
        XCTAssertLessThanOrEqual(listedWhileBlocked, 1 + 4 + 4, "root, the queue, and at most one blocked push per worker")
        let footprintBlocked = physFootprint()

        var peakQueued = 0
        while true {
            peakQueued = max(peakQueued, s.progress.queuedBatches)
            if s.drain(budget: 0).ended { break }
            usleep(2_000)
        }
        let r = s.finalize()
        XCTAssertTrue(r.isComplete)
        XCTAssertEqual(r.itemCount, 300 * 13)
        XCTAssertGreaterThan(r.merge.blockedPushes, 0)
        XCTAssertLessThanOrEqual(peakQueued, 4)
        XCTAssertLessThanOrEqual(r.merge.peakBacklog, 60 + 13, "entries in the queue stay under the bound (one batch may exceed it alone)")
        XCTAssertLessThan(physFootprint(), footprintBlocked + 64 * 1_048_576, "memory stays bounded")
        XCTAssertEqual(r.totalAllocated, t.groundTruth().bytes)
    }

    // MARK: Determinism (P2-10)

    /// Complete scans of the same tree give identical totals and identical hard link owners,
    /// whatever the worker count and scan order.
    func testCompleteScansAreDeterministic() throws {
        let t = TempTree()
        var rng = SeededRandom(seed: 99)
        for d in 0 ..< 120 {
            for f in 0 ..< 6 { t.file("d\(d)/s\(d % 7)/f\(f).dat", bytes: 1_000 * (1 + rng.below(40))) }
        }
        // Hard link groups spread over several folders, with equal and unequal names.
        for g in 0 ..< 12 {
            t.file("hl/g\(g)/orig.bin", bytes: 5_000 * (g + 1))
            for k in 0 ..< 1 + g % 4 { t.hardLink("hl/g\(g)/orig.bin", "d\(g * 9)/link\(g)-\(k).bin") }
        }
        t.symlink("d3", "ln")
        var results: [(bytes: UInt64, logical: UInt64, items: Int, owners: [String], sizes: [String: UInt64])] = []
        for workers in [1, 8, 3, 8] {
            var o = testOptions()
            o.workerCount = workers
            let (s, r) = try runScan(t.root, options: o)
            XCTAssertTrue(r.isComplete)
            let tree = s.tree
            var sizes: [String: UInt64] = [:]
            for i in 0 ..< tree.count where tree.isVisible(NodeID(i)) { sizes[tree.path(of: NodeID(i))] = tree.size[i] }
            results.append((r.totalAllocated, r.totalLogical, r.itemCount, tree.hardLinks.groups.map { tree.path(of: $0.owner) }.sorted(), sizes))
        }
        XCTAssertEqual(results[0].owners.count, 12)
        for r in results.dropFirst() {
            XCTAssertEqual(r.bytes, results[0].bytes)
            XCTAssertEqual(r.logical, results[0].logical)
            XCTAssertEqual(r.items, results[0].items)
            XCTAssertEqual(r.owners, results[0].owners, "hard link owners do not depend on scan order")
            XCTAssertEqual(r.sizes, results[0].sizes, "every node carries the same counted size")
        }
        XCTAssertEqual(results[0].bytes, t.groundTruth().bytes)
    }

    // MARK: Mutation gate with a reader in flight (P2-02)

    /// A mutation issued while an off-main reader is mid-layout cancels it; the reader's result
    /// belongs to the older generation and is discarded.
    func testMutationCancelsAReaderInFlightAndItsResultIsDiscarded() async throws {
        let (tree, _) = SyntheticTree.make(nodes: 200_000, seed: 3)
        tree.finalize()
        let gate = tree.mutationGate
        let token = try XCTUnwrap(gate.beginRead())
        let layouts = Counter()
        let outcome = Locked<Bool?>(nil)
        let reader = Thread {
            var wasCancelled = false
            while !token.isCancelled {
                let l = SquarifiedLayout.layout(tree: tree, order: tree.sizeOrder!, root: 0, width: 1600, height: 900, token: token)
                layouts.increment()
                wasCancelled = l.wasCancelled
            }
            // The reader stops, reports, and only then ends its read.
            outcome.withLock { $0 = wasCancelled || token.isCancelled }
            gate.endRead(token)
        }
        reader.start()
        while layouts.value == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        let g0 = gate.generation
        let victim = try XCTUnwrap(tree.visibleChildren(0).first)
        _ = await gate.mutate(tree) { m in m.detach(victim) }
        XCTAssertTrue(token.isCancelled, "the mutation cancelled the reader")
        XCTAssertEqual(gate.generation, g0 + 1)
        XCTAssertFalse(gate.isCurrent(token.generation), "the reader's result is from the older generation")
        let cancelledByGate = try XCTUnwrap(outcome.withLock { $0 })
        XCTAssertTrue(cancelledByGate, "the in-flight reader saw the cancellation and stopped")
        XCTAssertEqual(gate.activeReaders, 0)
        // A new read after the mutation is current again.
        let fresh = try XCTUnwrap(gate.beginRead())
        XCTAssertTrue(gate.isCurrent(fresh.generation))
        gate.endRead(fresh)
    }
}
