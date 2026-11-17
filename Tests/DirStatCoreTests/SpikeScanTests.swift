import XCTest
@testable import DirStatCore

/// Milestone 2 spike: accounting rules on synthetic entries (no fixture image needed).
final class SpikeScanTests: XCTestCase {
    private func file(_ path: String, alloc: Int64, dev: Int32 = 1, id: UInt64, links: UInt32 = 1,
                      cloneID: UInt64 = 0, priv: Int64 = -1, ext: UInt64? = nil) -> SpikeEntry {
        var e = SpikeEntry()
        e.path = path; e.type = .file; e.allocSize = alloc; e.logicalSize = alloc
        e.devID = dev; e.fileID = id; e.linkCount = links; e.cloneID = cloneID; e.privateSize = priv
        if let ext { e.extFlags = ext; e.hasExtFlags = true }
        return e
    }

    func testHardLinksCountedOncePerDeviceAndFileID() {
        let acc = SpikeAccumulator()
        acc.add(file("/a/x", alloc: 4096, id: 7, links: 3), collect: false)
        acc.add(file("/b/x", alloc: 4096, id: 7, links: 3), collect: false)
        acc.add(file("/c/x", alloc: 4096, dev: 2, id: 7, links: 2), collect: false)  // same ID, other volume
        let r = spikeFinalize([acc], options: SpikeScanOptions(), root: "/", wall: 0)
        XCTAssertEqual(r.allocRaw, 3 * 4096)
        XCTAssertEqual(r.allocHardlinkDeduped, 2 * 4096)
        XCTAssertEqual(r.hardLinkGroups, 2)
        XCTAssertEqual(r.hardLinkGroupsWithUnseenLinks, 2)  // 2 of 3 seen; 1 of 2 seen
    }

    func testOwnerRuleIsDeterministicOverAnySubset() {
        let links = ["/z/b", "/a/c", "/a/b", "/m"]
        XCTAssertEqual(spikeHardLinkOwner(links), "/a/b")
        XCTAssertEqual(spikeHardLinkOwner(links.reversed()), "/a/b")
        // Trash the owner: ownership moves to the next path; undo restores it.
        XCTAssertEqual(spikeHardLinkOwner(links.filter { $0 != "/a/b" }), "/a/c")
        XCTAssertEqual(spikeHardLinkOwner([]), nil)
    }

    func testPureCloneFamilyChargedOnceAndPartialCloneVariants() {
        let acc = SpikeAccumulator()
        let mib: Int64 = 1 << 20
        // Fixture shape: three pure clones (same clone ID, private 0) and one partially modified clone.
        acc.add(file("/orig", alloc: 8 * mib, id: 1, cloneID: 1, priv: 0, ext: 0x41), collect: false)
        acc.add(file("/c1", alloc: 8 * mib, id: 2, cloneID: 1, priv: 0, ext: 0x41), collect: false)
        acc.add(file("/c2", alloc: 8 * mib, id: 3, cloneID: 1, priv: 0, ext: 0x41), collect: false)
        acc.add(file("/mod", alloc: 8 * mib, id: 4, cloneID: 4, priv: mib, ext: 0x1), collect: false)
        let r = spikeFinalize([acc], options: SpikeScanOptions(), root: "/", wall: 0)
        XCTAssertEqual(r.allocHardlinkDeduped, 32 * mib)   // policy (a): matches du
        XCTAssertEqual(r.allocCloneAware, 16 * mib)        // b1: pure family once, partial in full
        XCTAssertEqual(r.allocCloneAwarePrivate, 9 * mib)  // b2: partial at private size (statfs truth)
    }
}
