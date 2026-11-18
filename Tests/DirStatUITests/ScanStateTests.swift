import Darwin
import DirStatCore
import XCTest
@testable import DirStatUI

final class ScanStateMachineTests: XCTestCase {
    typealias M = ScanStateMachine

    func testHappyPath() {
        XCTAssertEqual(M.next(.idle, .started), .scanning)
        XCTAssertEqual(M.next(.scanning, .ended), .finalizing)
        XCTAssertEqual(M.next(.finalizing, .finalized(endReason: .completed, nothingToShow: nil)), .loaded(.complete))
    }

    func testStopWithListingsGoesThroughFinalizeToPartial() {
        XCTAssertEqual(M.next(.scanning, .stopRequested(listedAny: true)), .finalizing)
        XCTAssertEqual(M.next(.finalizing, .finalized(endReason: .stopped, nothingToShow: nil)), .loaded(.partial(.stopped)))
    }

    func testStopBeforeAnythingListedReturnsToStart() {
        XCTAssertEqual(M.next(.scanning, .stopRequested(listedAny: false)), .idle)
    }

    func testDisconnectAndVanishedRootEndLikeStop() {
        XCTAssertEqual(M.next(.finalizing, .finalized(endReason: .volumeDisconnected, nothingToShow: nil)),
                       .loaded(.partial(.volumeDisconnected)))
        XCTAssertEqual(M.next(.finalizing, .finalized(endReason: .rootVanished, nothingToShow: nil)),
                       .loaded(.partial(.rootVanished)))
    }

    func testFailures() {
        XCTAssertEqual(M.next(.idle, .startFailed(.rootMissing("/x"))), .failed(.rootMissing("/x")))
        XCTAssertEqual(M.next(.failed(.rootMissing("/x")), .startFailed(.notAFolder("/f"))), .failed(.notAFolder("/f")))
        // Results on screen stay when a new root cannot be opened.
        XCTAssertEqual(M.next(.loaded(.complete), .startFailed(.rootMissing("/x"))), .loaded(.complete))
        XCTAssertNil(M.next(.scanning, .startFailed(.rootMissing("/x"))))
        XCTAssertEqual(M.next(.finalizing, .finalized(endReason: .completed, nothingToShow: .empty("/e"))), .failed(.empty("/e")))
    }

    func testRestartFromAnyState() {
        for s: ScanState in [.idle, .scanning, .finalizing, .loaded(.complete), .loaded(.partial(.stopped)), .failed(.empty("/"))] {
            XCTAssertEqual(M.next(s, .started), .scanning)
        }
    }

    func testIllegalEventsAreIgnored() {
        XCTAssertNil(M.next(.idle, .ended))
        XCTAssertNil(M.next(.idle, .stopRequested(listedAny: true)))
        XCTAssertNil(M.next(.loaded(.complete), .stopRequested(listedAny: true)), "Stop does nothing once loaded")
        XCTAssertNil(M.next(.finalizing, .stopRequested(listedAny: true)))
        XCTAssertNil(M.next(.scanning, .finalized(endReason: .completed, nothingToShow: nil)))
        XCTAssertNil(M.next(.loaded(.complete), .ended))
    }

    func testStateHelpers() {
        XCTAssertTrue(ScanState.scanning.isBusy)
        XCTAssertTrue(ScanState.finalizing.isBusy)
        XCTAssertTrue(ScanState.finalizing.hasTree)
        XCTAssertFalse(ScanState.failed(.empty("/")).hasTree)
        XCTAssertEqual(ScanState.loaded(.partial(.stopped)).completeness?.isPartial, true)
        XCTAssertEqual(PartialReason.stopped.bannerText, "Scan stopped early. Marked sizes are lower bounds.")
        XCTAssertEqual(PartialReason.volumeDisconnected.bannerText, "Volume was disconnected. Marked sizes are lower bounds.")
    }
}

/// `AppState` driven by real scans of small temporary folders, ticking by hand.
@MainActor
final class AppStateScanTests: XCTestCase {
    private var root = ""
    private var suite = ""

    override func setUp() async throws {
        let base = String(cString: realpath(NSTemporaryDirectory(), nil)!)
        root = base + "/mds-ui-\(UUID().uuidString.prefix(8))"
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/A/A1", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/B", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/A/A1/deep.png", contents: Data(count: 50_000))
        fm.createFile(atPath: root + "/A/a.txt", contents: Data(count: 9_000))
        fm.createFile(atPath: root + "/B/b.jpg", contents: Data(count: 20_000))
        fm.createFile(atPath: root + "/x.txt", contents: Data(count: 100))
        suite = "mds-ui-tests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func makeApp(access: FullDiskAccessStatus = .granted, hook: (@Sendable (String) -> Int32)? = nil) -> AppState {
        var o = ScanOptions()
        o.nodeCapacity = 1 << 14
        o.openHook = hook
        let code: Int32 = access == .granted ? 0 : access == .notGranted ? EPERM : EIO
        return AppState(defaults: UserDefaults(suiteName: suite)!,
                        probe: FullDiskAccessProbe(paths: ["/probe"]) { _ in code },
                        scanOptions: o, usesTimer: false)
    }

    /// Ticks until the scan ends, then finalizes (what the timer and the scheduled task do).
    private func runToLoaded(_ app: AppState, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        XCTAssertTrue(app.state.isFinalizing, "scan ended: \(app.state)", file: file, line: line)
        app.finalizeNow()
    }

    func testCompleteScanLoads() throws {
        let app = makeApp()
        XCTAssertTrue(app.startScan(path: root))
        XCTAssertEqual(app.state, .scanning)
        XCTAssertNotNil(app.tree, "the tree is readable from the moment scanning starts")
        XCTAssertFalse(app.canMutate)
        XCTAssertFalse(app.canZoom)
        runToLoaded(app)
        XCTAssertEqual(app.state, .loaded(.complete))
        XCTAssertNotNil(app.result)
        XCTAssertTrue(app.canMutate)
        XCTAssertTrue(app.canZoom)
        XCTAssertEqual(app.tree?.itemCount[0], 7)
        XCTAssertEqual(app.recents.paths.first, root)
        XCTAssertEqual(app.scanGeneration, 1)
    }

    func testMissingRootFailsWithoutResults() {
        let app = makeApp()
        XCTAssertFalse(app.startScan(path: root + "/nope"))
        XCTAssertEqual(app.state, .failed(.rootMissing(root + "/nope")))
        XCTAssertNil(app.tree)
    }

    func testFileRootIsRefused() {
        let app = makeApp()
        XCTAssertFalse(app.startScan(path: root + "/x.txt"))
        XCTAssertEqual(app.state, .failed(.notAFolder(root + "/x.txt")))
    }

    func testFailedStartKeepsLoadedResults() {
        let app = makeApp()
        app.startScan(path: root)
        runToLoaded(app)
        let tree = app.tree
        app.showNewScan()
        XCTAssertTrue(app.isNewScanOverlayShown)
        XCTAssertFalse(app.startScan(path: root + "/gone"))
        XCTAssertEqual(app.state, .loaded(.complete))
        XCTAssertTrue(app.tree === tree, "the loaded tree is discarded only when a new scan starts")
        XCTAssertEqual(app.startError, .rootMissing(root + "/gone"))
        XCTAssertTrue(app.isNewScanOverlayShown)
    }

    func testNewScanOverlayKeepsResultsUntilScanStarts() {
        let app = makeApp()
        app.startScan(path: root)
        runToLoaded(app)
        let old = app.tree
        app.showNewScan()
        XCTAssertTrue(app.isNewScanOverlayShown)
        XCTAssertTrue(app.tree === old)
        XCTAssertTrue(app.handleEscape(), "Escape dismisses the overlay")
        XCTAssertFalse(app.isNewScanOverlayShown)
        XCTAssertTrue(app.tree === old)
        app.showNewScan()
        app.startScan(path: root + "/A")
        XCTAssertFalse(app.isNewScanOverlayShown)
        XCTAssertFalse(app.tree === old)
        XCTAssertEqual(app.state, .scanning)
    }

    func testStopBeforeRootListedReturnsToStartScreen() {
        let app = makeApp(hook: { rel in
            if rel.isEmpty { usleep(400_000) }
            return 0
        })
        app.startScan(path: root)
        app.stop()
        XCTAssertEqual(app.state, .idle)
        XCTAssertNil(app.tree)
    }

    func testStopKeepsPartialResults() {
        // Folder A blocks for a while; the root is listed, then Stop.
        let app = makeApp(hook: { rel in
            if rel == "A" { usleep(400_000) }
            return 0
        })
        app.startScan(path: root)
        let deadline = Date().addingTimeInterval(5)
        while app.tree?.directoryState(0) == .pending && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        app.stop()
        XCTAssertEqual(app.state, .finalizing, "finalize runs on partial results")
        XCTAssertFalse(app.canMutate, "nothing mutates the tree until loaded (P2-09)")
        app.finalizeNow()
        XCTAssertEqual(app.state, .loaded(.partial(.stopped)))
        XCTAssertTrue(app.canMutate)
        XCTAssertGreaterThan(app.result?.incompleteFolders ?? 0, 0)
    }

    func testEscapeNeverStopsAScan() {
        let app = makeApp(hook: { _ in usleep(50_000); return 0 })
        app.startScan(path: root)
        XCTAssertFalse(app.handleEscape())
        XCTAssertEqual(app.state, .scanning)
        app.stop()
    }

    func testEscapeRoutingThroughAppState() {
        let app = makeApp()
        app.startScan(path: root)
        runToLoaded(app)
        let ql = FakeQuickLook()
        app.quickLook = ql
        app.selection.setHighlight(1, origin: .extensionList)
        app.showNewScan()
        ql.open = true
        XCTAssertTrue(app.handleEscape())
        XCTAssertFalse(ql.open, "Quick Look closes first")
        XCTAssertTrue(app.isNewScanOverlayShown)
        XCTAssertTrue(app.handleEscape())
        XCTAssertFalse(app.isNewScanOverlayShown, "then the overlay")
        XCTAssertEqual(app.selection.highlightedExtension, 1)
        XCTAssertTrue(app.handleEscape())
        XCTAssertNil(app.selection.highlightedExtension, "then the highlight")
        XCTAssertFalse(app.handleEscape())
        XCTAssertEqual(app.state, .loaded(.complete), "Escape never zooms out or rescans")
    }

    func testUnreadableRootIsANonModalFailure() {
        let app = makeApp(access: .notGranted, hook: { rel in rel.isEmpty ? EPERM : 0 })
        app.startScan(path: root)
        runToLoaded(app)
        XCTAssertEqual(app.state, .failed(.cannotRead(root, errno: EPERM)))
        XCTAssertNil(app.tree)
    }

    func testEmptyFolderHasNothingToShow() throws {
        try FileManager.default.createDirectory(atPath: root + "/empty", withIntermediateDirectories: false)
        let app = makeApp()
        app.startScan(path: root + "/empty")
        runToLoaded(app)
        XCTAssertEqual(app.state, .failed(.empty(root + "/empty")))
    }

    func testInaccessibleCountsSplitByCause() {
        let app = makeApp(access: .notGranted, hook: { rel in
            switch rel {
            case "A": return EPERM
            case "B": return EACCES
            default: return 0
            }
        })
        app.startScan(path: root)
        runToLoaded(app)
        XCTAssertEqual(app.inaccessibleNotes.map(\.cause), [.needsFullDiskAccess, .otherOwners])
        XCTAssertTrue(app.inaccessibleNotes[0].offersGrantAccess)
    }

    func testFullDiskAccessIsProbedAtEveryScanStart() {
        let flag = AccessFlag()
        let app = AppState(defaults: UserDefaults(suiteName: suite)!,
                           probe: FullDiskAccessProbe(paths: ["/p"]) { _ in flag.granted ? 0 : EPERM },
                           scanOptions: { var o = ScanOptions(); o.nodeCapacity = 1 << 14; return o }(), usesTimer: false)
        XCTAssertEqual(app.fullDiskAccess, .notGranted)
        flag.granted = true
        app.startScan(path: root)
        XCTAssertEqual(app.fullDiskAccess, .granted)
        app.stop()
    }

    func testRescanRestoresSelectionAndZoomByPath() throws {
        let app = makeApp()
        app.startScan(path: root)
        runToLoaded(app)
        let tree = try XCTUnwrap(app.tree)
        let a1 = try XCTUnwrap(tree.node(atPath: root + "/A/A1"))
        let deep = try XCTUnwrap(tree.node(atPath: root + "/A/A1/deep.png"))
        app.selection.zoom(to: a1, origin: .treemap)
        app.selection.select(deep, origin: .treemap)
        app.selection.setHighlight(2, origin: .extensionList)
        app.treeMemory.expanded = [0, tree.node(atPath: root + "/A")!]
        app.treeMemory.sort = ChildSort(.name, ascending: true)
        let restore = app.captureRestore(from: tree)
        XCTAssertEqual(restore.selectedPath, root + "/A/A1/deep.png")
        XCTAssertEqual(restore.zoomRootPath, root + "/A/A1")
        XCTAssertEqual(restore.expandedPaths, [root, root + "/A"])

        app.startScan(path: root, restore: restore)
        XCTAssertEqual(app.scanGeneration, 2)
        XCTAssertNil(app.selection.highlightedExtension, "the highlight is cleared")
        XCTAssertEqual(app.restore?.expandedPaths, [root, root + "/A"], "handed to the tree pane")
        XCTAssertEqual(app.treeMemory.sort, ChildSort(.name, ascending: true))
        runToLoaded(app)
        let newTree = try XCTUnwrap(app.tree)
        XCTAssertFalse(newTree === tree)
        XCTAssertEqual(app.selection.selected.map { newTree.path(of: $0) }, root + "/A/A1/deep.png")
        XCTAssertEqual(newTree.path(of: app.selection.zoomRoot), root + "/A/A1")
    }

    func testRescanZoomFallsBackToDeepestExistingAncestor() throws {
        let app = makeApp()
        app.startScan(path: root)
        runToLoaded(app)
        let tree = try XCTUnwrap(app.tree)
        app.selection.zoom(to: try XCTUnwrap(tree.node(atPath: root + "/A/A1")), origin: .treemap)
        let restore = app.captureRestore(from: tree)
        try FileManager.default.removeItem(atPath: root + "/A/A1")
        app.startScan(path: root, restore: restore)
        runToLoaded(app)
        let newTree = try XCTUnwrap(app.tree)
        XCTAssertEqual(newTree.path(of: app.selection.zoomRoot), root + "/A")
    }

    func testDropOfAFileIsRefused() {
        let app = makeApp()
        app.handleDrop(path: root + "/x.txt")
        XCTAssertEqual(app.toast, "Drop a folder or volume")
        XCTAssertEqual(app.state, .idle)
    }

    func testMissingRecentIsRemovedWhenClicked() {
        let app = makeApp()
        app.recents.add(root + "/gone")
        let entry = app.recents.entries.first!
        XCTAssertFalse(entry.exists, "shown dimmed")
        app.openRecent(entry)
        XCTAssertTrue(app.recents.paths.isEmpty)
    }

    func testUnitsPreferenceAppliesLive() {
        let app = makeApp()
        XCTAssertEqual(app.formatter.units, .decimal)
        app.preferences.units = .binary
        XCTAssertEqual(app.formatter.units, .binary)
        XCTAssertEqual(Preferences(defaults: UserDefaults(suiteName: suite)!).units, .binary, "persisted")
    }

    func testFirstRunSheetShownOnceOnlyWithoutAccess() {
        let app = makeApp(access: .notGranted)
        app.launch()
        XCTAssertTrue(app.isFullDiskAccessSheetShown)
        app.dismissFullDiskAccessSheet(openSettings: false)
        XCTAssertFalse(app.isFullDiskAccessSheetShown)
        let again = makeApp(access: .notGranted)
        again.launch()
        XCTAssertFalse(again.isFullDiskAccessSheetShown, "shown once; then only the status bar item")
        UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite)
        let granted = makeApp(access: .granted)
        granted.launch()
        XCTAssertFalse(granted.isFullDiskAccessSheetShown)
    }
}

@MainActor
final class FakeQuickLook: QuickLookControlling {
    var open = false
    var isQuickLookOpen: Bool { open }
    func closeQuickLook() { open = false }
}

final class AccessFlag: @unchecked Sendable {
    var granted = false
}

// Milestone 9 additions.

extension ScanStateMachineTests {
    /// Every state against every event: exactly the legal transitions move, everything else is ignored.
    func testFullTransitionTable() {
        let states: [ScanState] = [.idle, .scanning, .finalizing, .loaded(.complete), .loaded(.partial(.stopped)),
                                   .failed(.rootMissing("/x"))]
        let fail = ScanFailure.rootMissing("/y")
        for s in states {
            // started: legal everywhere.
            XCTAssertEqual(M.next(s, .started), .scanning, "\(s)")
            // startFailed: never mid-scan; results stay when loaded; otherwise the failure shows.
            switch s {
            case .scanning, .finalizing: XCTAssertNil(M.next(s, .startFailed(fail)), "\(s)")
            case .loaded: XCTAssertEqual(M.next(s, .startFailed(fail)), s)
            default: XCTAssertEqual(M.next(s, .startFailed(fail)), .failed(fail))
            }
            // stopRequested and ended: only while scanning.
            for listed in [true, false] {
                let n = M.next(s, .stopRequested(listedAny: listed))
                if s == .scanning { XCTAssertEqual(n, listed ? .finalizing : .idle) } else { XCTAssertNil(n, "\(s)") }
            }
            XCTAssertEqual(M.next(s, .ended), s == .scanning ? .finalizing : nil, "\(s)")
            // finalized: only from finalizing, for each end reason.
            let reasons: [(ScanEndReason, ScanState)] = [
                (.completed, .loaded(.complete)), (.stopped, .loaded(.partial(.stopped))),
                (.volumeDisconnected, .loaded(.partial(.volumeDisconnected))),
                (.rootVanished, .loaded(.partial(.rootVanished))),
            ]
            for (reason, expected) in reasons {
                let n = M.next(s, .finalized(endReason: reason, nothingToShow: nil))
                if s == .finalizing { XCTAssertEqual(n, expected) } else { XCTAssertNil(n, "\(s) \(reason)") }
            }
        }
    }

    func testEveryPartialReasonHasItsOwnBanner() {
        let texts = [PartialReason.stopped, .volumeDisconnected, .rootVanished].map(\.bannerText)
        XCTAssertEqual(Set(texts).count, 3)
        XCTAssertTrue(texts.allSatisfy { $0.hasSuffix("Marked sizes are lower bounds.") })
        XCTAssertNil(PartialReason(.completed))
    }
}

@MainActor
extension AppStateScanTests {
    func testRootMovedMidScanLoadsPartialWithItsReason() throws {
        let gate = DispatchSemaphore(value: 0)
        let app = makeApp(hook: { rel in
            if rel == "A" { _ = gate.wait(timeout: .now() + 5) }
            return 0
        })
        app.startScan(path: root)
        let deadline = Date().addingTimeInterval(5)
        while app.tree?.directoryState(0) == .pending && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        // Move the root away while folder A is still blocked: the watcher ends the scan.
        try FileManager.default.moveItem(atPath: root, toPath: root + "-moved")
        defer { try? FileManager.default.moveItem(atPath: root + "-moved", toPath: root) }
        let ended = Date().addingTimeInterval(5)
        while app.state.isScanning && Date() < ended {
            app.tick()
            usleep(2_000)
        }
        gate.signal()
        XCTAssertTrue(app.state.isFinalizing, "the scanner ended the scan by itself: \(app.state)")
        app.finalizeNow()
        XCTAssertEqual(app.state, .loaded(.partial(.rootVanished)))
        XCTAssertNotNil(app.tree, "the partial tree stays on screen")
        XCTAssertGreaterThan(app.result?.incompleteFolders ?? 0, 0)
    }

    func testVolumeDisconnectedMidScanLoadsPartialWithItsReason() throws {
        // A throwaway disk image, force-detached while a folder is blocked.
        let base = String(cString: realpath(NSTemporaryDirectory(), nil)!)
        let image = base + "/mds-disc-\(UUID().uuidString.prefix(8)).dmg"
        let volName = "MDSDisc\(UUID().uuidString.prefix(6))"
        func run(_ args: [String]) -> (Int32, String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            do { try p.run() } catch { return (-1, "\(error)") }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        let created = run(["create", "-size", "8m", "-fs", "APFS", "-volname", volName, image])
        try XCTSkipIf(created.0 != 0, "hdiutil could not create an image: \(created.1)")
        let mount = "/Volumes/\(volName)"
        let attached = run(["attach", image, "-nobrowse", "-mountpoint", mount])
        guard attached.0 == 0 else {
            try? FileManager.default.removeItem(atPath: image)
            throw XCTSkip("hdiutil could not attach: \(attached.1)")
        }
        defer {
            _ = run(["detach", mount, "-force"])
            try? FileManager.default.removeItem(atPath: image)
        }
        try FileManager.default.createDirectory(atPath: mount + "/A", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: mount + "/A/a.bin", contents: Data(count: 20_000))
        FileManager.default.createFile(atPath: mount + "/top.bin", contents: Data(count: 5_000))

        let gate = DispatchSemaphore(value: 0)
        let app = makeApp(hook: { rel in
            if rel == "A" { _ = gate.wait(timeout: .now() + 8) }
            return 0
        })
        app.startScan(path: mount)
        let deadline = Date().addingTimeInterval(5)
        while app.tree?.directoryState(0) == .pending && Date() < deadline {
            app.tick()
            usleep(1_000)
        }
        // Detach on another thread and keep the main run loop turning, as in the real app
        // (launched apps hold workspace observers that need the main thread to answer).
        let detached = DispatchSemaphore(value: 0)
        let detachStatus = LockedList()
        Thread.detachNewThread {
            detachStatus.append("\(run(["detach", mount, "-force"]).0)")
            detached.signal()
        }
        let ended = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < ended {
            app.tick()
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
        gate.signal()
        XCTAssertEqual(detached.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(detachStatus.items, ["0"])
        // The run loop was turning, so the scheduled finalize may already have run.
        XCTAssertTrue(app.state.isFinalizing || app.state.isLoaded, "the scanner noticed the disconnect: \(app.state)")
        if app.state.isFinalizing { app.finalizeNow() }
        XCTAssertEqual(app.state, .loaded(.partial(.volumeDisconnected)))
        XCTAssertNotNil(app.tree)
    }

    func testEscapeInsideAScanOnlyTouchesWhatIsOpen() {
        let app = makeApp(hook: { _ in usleep(30_000); return 0 })
        app.startScan(path: root)
        XCTAssertEqual(app.state, .scanning)
        // Nothing open: the key passes through.
        XCTAssertFalse(app.handleEscape())
        // The overlay can be open during a scan: Escape closes it, the scan carries on.
        app.showNewScan()
        XCTAssertTrue(app.handleEscape())
        XCTAssertFalse(app.isNewScanOverlayShown)
        XCTAssertEqual(app.state, .scanning)
        // Quick Look beats everything and also leaves the scan alone.
        let ql = FakeQuickLook()
        app.quickLook = ql
        ql.open = true
        XCTAssertTrue(app.handleEscape())
        XCTAssertFalse(ql.open)
        XCTAssertEqual(app.state, .scanning)
        XCTAssertFalse(app.handleEscape())
        app.stop()
    }

    func testStopWhileFinalizingAndAfterLoadChangesNothing() {
        let app = makeApp()
        app.startScan(path: root)
        let deadline = Date().addingTimeInterval(10)
        while app.state.isScanning && Date() < deadline { app.tick(); usleep(1_000) }
        XCTAssertEqual(app.state, .finalizing)
        app.stop()
        XCTAssertEqual(app.state, .finalizing, "Stop is only for scanning")
        app.finalizeNow()
        XCTAssertEqual(app.state, .loaded(.complete))
        app.stop()
        XCTAssertEqual(app.state, .loaded(.complete))
    }
}
