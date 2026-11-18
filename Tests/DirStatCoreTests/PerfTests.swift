import Darwin
import Foundation
import XCTest
@testable import DirStatCore

/// Performance assertions against the locked budgets (P2-09, P2-16). They stay in the suite
/// behind `MDS_PERF=1` (CI never sets it, P1-58) and are meant for an optimized build on a quiet
/// machine:
///
///     MDS_PERF=1 swift test -c release -Xswiftc -enable-testing --filter PerfTests
///
/// `MDS_PERF_PATH` picks the real tree for the scan budget (default `/Applications`; the home
/// folder gives the full 6M node check). Budgets are the locked values from
/// `architecture-decisions.md`.
@MainActor
final class PerfTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MDS_PERF"] == "1",
                          "performance assertions run only with MDS_PERF=1 (local runs, never CI)")
    }

    private func footprint() -> (current: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? (info.phys_footprint, UInt64(max(info.ledger_phys_footprint_peak, 0))) : (0, 0)
    }

    /// Finalize within 250 ms and the store within 80 B/node on the 5M node synthetic tree.
    func testFiveMillionNodeFinalizeAndStoreBudgets() {
        let base = footprint()
        let (tree, stats) = SyntheticTree.make(nodes: 5_000_000, seed: 1)
        XCTAssertGreaterThanOrEqual(stats.nodes, 4_900_000)
        let t = tree.finalize()
        print("perf: finalize \(String(format: "%.1f", t.total)) ms (hard links \(String(format: "%.1f", t.hardLinks)), sizeOrder \(String(format: "%.1f", t.sizeOrder)), extension stats \(String(format: "%.1f", t.extensionStats)))")
        XCTAssertLessThanOrEqual(t.total, 250, "finalize at 5M nodes: locked budget 250 ms")

        let counted = tree.memoryBreakdown().reduce(0) { $0 + $1.bytes }
        let perNode = Double(counted) / Double(tree.count)
        let after = footprint()
        let footprintPerNode = Double(after.current &- base.current) / Double(tree.count)
        print("perf: store counted \(String(format: "%.1f", perNode)) B/node, footprint after finalize \(String(format: "%.1f", footprintPerNode)) B/node, peak \(String(format: "%.1f", Double(after.peak &- base.current) / Double(tree.count))) B/node")
        XCTAssertLessThanOrEqual(perNode, 80, "locked budget after finalize: 80 B/node")
        XCTAssertLessThanOrEqual(footprintPerNode, 80)
        XCTAssertLessThanOrEqual(Double(after.peak &- base.current) / Double(tree.count), 104, "locked budget during a scan: 104 B/node")
    }

    /// Scan throughput against `du`, the merge tick, stop latency and memory on a real tree.
    func testRealTreeScanBudgets() throws {
        let path = ProcessInfo.processInfo.environment["MDS_PERF_PATH"] ?? "/Applications"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "\(path) does not exist")
        let base = footprint()
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let (s, r) = try runScan(path, options: { var o = ScanOptions(); o.nodeCapacity = 1 << 25; return o }())
        let scanSeconds = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e9
        let after = footprint()

        let d0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let du = try XCTUnwrap(duKiB(path))
        let duSeconds = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - d0) / 1e9

        let n = Double(s.tree.count)
        print("perf: \(path): \(s.tree.count) nodes, scan \(String(format: "%.2f", scanSeconds)) s vs du \(String(format: "%.2f", duSeconds)) s (\(String(format: "%.1f", duSeconds / scanSeconds))x), longest merge tick \(String(format: "%.1f", r.merge.longestTickMs)) ms, merging \(String(format: "%.2f", r.merge.seconds)) s, finalize \(String(format: "%.1f", r.finalize.total)) ms, footprint \(String(format: "%.1f", Double(after.current &- base.current) / n)) B/node, peak \(String(format: "%.1f", Double(after.peak &- base.current) / n)) B/node")
        XCTAssertTrue(r.isComplete || r.inaccessiblePrivacy > 0)
        XCTAssertLessThanOrEqual(scanSeconds * 2, duSeconds, "scan must be at least 2x faster than du -sk")
        let diff = abs(Double(r.totalAllocated / 1024) - Double(du))
        XCTAssertLessThanOrEqual(diff / Double(max(du, 1)), 0.005, "total within 0.5% of du (the tree may change while it is measured)")
        XCTAssertLessThanOrEqual(r.merge.longestTickMs, ScanSession.maxDrainBudget * 1000 + 25, "main-actor merge tick stays near its budget")
        XCTAssertLessThanOrEqual(r.finalize.total, 250)
        XCTAssertEqual(r.abandonedWorkers, 0)
        if s.tree.count >= 1_000_000 {
            // The peak counter is process-wide: only meaningful when this test set a new peak.
            if after.peak > base.peak {
                XCTAssertLessThanOrEqual(Double(after.peak &- base.current) / n, 104, "peak footprint budget")
            }
            XCTAssertLessThanOrEqual(Double(after.current &- base.current) / n, 80 * 1.02, "after-finalize footprint budget (2% for measurement noise)")
        }
    }

    /// Stop latency on a million node tree, with the scan well under way.
    func testStopLatencyOnAMillionNodeTree() throws {
        let root = try BigTree.ensure()
        var o = ScanOptions()
        o.nodeCapacity = 1 << 21
        var worst = 0.0
        for _ in 0 ..< 5 {
            let s = try ScanSession(path: root, options: o)
            s.start()
            while s.tree.count < 200_000 && !s.drain().ended { usleep(200) }
            let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            s.stop()
            worst = max(worst, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6)
            s.finalize()
        }
        print("perf: worst stop() on 1M nodes: \(String(format: "%.1f", worst)) ms")
        XCTAssertLessThan(worst, 200)
    }
}
