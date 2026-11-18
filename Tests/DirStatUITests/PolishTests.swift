import DirStatCore
@testable import DirStatUI
import QuartzCore
import XCTest

/// Milestone 15: Settings, persistence across launches, the launch location check, the zoom
/// transition geometry, treemap keyboard navigation and its VoiceOver text, pane focus order.
@MainActor
final class PolishTests: XCTestCase {
    nonisolated(unsafe) private var suite: String!
    nonisolated(unsafe) private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "mds-polish-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    // MARK: Settings

    func testSettingsDefaultsPersistAndClamp() {
        let p = Preferences(defaults: defaults)
        XCTAssertEqual(p.units, .decimal)
        XCTAssertTrue(p.showsLogicalSizeTooltip, "on by default")
        XCTAssertEqual(p.treemapLighting, 1)
        p.showsLogicalSizeTooltip = false
        p.treemapLighting = 1.6
        p.units = .binary
        let q = Preferences(defaults: defaults)
        XCTAssertFalse(q.showsLogicalSizeTooltip)
        XCTAssertEqual(q.treemapLighting, 1.6)
        XCTAssertEqual(q.units, .binary)
        q.treemapLighting = 7
        XCTAssertEqual(q.treemapLighting, CushionParams.lightingRange.upperBound, "clamped")
        defaults.set(-3.0, forKey: Preferences.lightingKey)
        XCTAssertEqual(Preferences(defaults: defaults).treemapLighting, CushionParams.lightingRange.lowerBound,
                       "a stored value out of range is clamped")
    }

    func testLightingScalesTheRidgeAndFlatIsUniform() {
        let base = CushionParams()
        XCTAssertEqual(base.withLighting(1).height, base.height)
        XCTAssertEqual(base.withLighting(2).height, base.height * 2, accuracy: 1e-12)
        XCTAssertEqual(base.withLighting(0).height, base.height * 0.2, accuracy: 1e-12, "the flat end keeps a faint relief")
        XCTAssertEqual(base.withLighting(5).height, base.height * 2, accuracy: 1e-12, "clamped to the range")

        // The flat end shades far less than the default: one file's tile varies by a few levels.
        let t = FileTree(rootName: "r", extensions: ["", "dat"], reserveNodes: 8)
        t.beginChildren(of: 0)
        t.appendChild(name: Array("a.dat".utf8), isDirectory: false, size: 100, ext: 1, mtime: 0)
        t.endChildren()
        t.rollUp()
        t.finalize()
        func pixels(_ lighting: Double) -> Set<UInt32> {
            let req = TreemapRequest(root: 0, width: 40, height: 30, parallel: false, lighting: lighting)
            guard case .frame(let f) = TreemapPipeline.render(tree: t, order: t.sizeOrder, palette: TreemapPalette(tree: t),
                                                              request: req) else { XCTFail("no frame"); return [] }
            let data = f.image.dataProvider!.data! as Data
            return data.withUnsafeBytes { Set($0.bindMemory(to: UInt32.self)) }
        }
        func spread(_ lighting: Double) -> Int {
            let reds = pixels(lighting).map { Int($0 & 0xFF) }
            return (reds.max() ?? 0) - (reds.min() ?? 0)
        }
        XCTAssertLessThan(spread(0.2), spread(1) / 3, "nearly flat")
        XCTAssertLessThan(spread(1), spread(2), "stronger relief")
    }

    // MARK: State across launches

    func testTreeSortPersistsAcrossLaunches() {
        let a = AppState(defaults: defaults, probe: FullDiskAccessProbe(opener: { _ in 0 }), usesTimer: false)
        XCTAssertEqual(a.treeMemory.sort, .sizeDescending)
        a.treeMemory.sort = ChildSort(.modified, ascending: true)
        let b = AppState(defaults: defaults, probe: FullDiskAccessProbe(opener: { _ in 0 }), usesTimer: false)
        XCTAssertEqual(b.treeMemory.sort, ChildSort(.modified, ascending: true))
        for key in ChildSortKey.allCases {
            for asc in [true, false] {
                let s = ChildSort(key, ascending: asc)
                XCTAssertEqual(TreePaneMemory.decode(TreePaneMemory.encode(s)), s)
            }
        }
        XCTAssertNil(TreePaneMemory.decode("size"))
        XCTAssertNil(TreePaneMemory.decode("bogus.asc"))
    }

    func testExtensionSortPersistsAcrossLaunches() {
        let c = ExtensionTableController(selection: SelectionModel(), defaults: defaults)
        XCTAssertEqual(c.sort, .default)
        c.setSort(ExtensionSort(column: .files, ascending: true))
        let d = ExtensionTableController(selection: SelectionModel(), defaults: defaults)
        XCTAssertEqual(d.sort, ExtensionSort(column: .files, ascending: true))
        XCTAssertEqual(d.tableView.sortDescriptors.first?.key, "files")
        XCTAssertEqual(d.tableView.autosaveName, ExtensionTableController.autosaveName, "column widths autosave")
        XCTAssertNil(ExtensionSort(encoded: "color.asc"), "the swatch column does not sort")
        XCTAssertNil(ExtensionTableController(selection: SelectionModel()).tableView.autosaveName, "tests do not autosave")
    }

    // MARK: Launch location (P1-37)

    func testLaunchLocationNeedsMoveFromADiskImageOrTranslocation() {
        XCTAssertTrue(LaunchLocation.needsMove(bundlePath: "/Volumes/MikeDirStat/MikeDirStat.app", isOnReadOnlyVolume: true))
        XCTAssertTrue(LaunchLocation.needsMove(
            bundlePath: "/private/var/folders/xy/T/AppTranslocation/1234-ABCD/d/MikeDirStat.app", isOnReadOnlyVolume: false))
        XCTAssertFalse(LaunchLocation.needsMove(bundlePath: "/Applications/MikeDirStat.app", isOnReadOnlyVolume: false))
        XCTAssertTrue(LaunchLocation.isOnReadOnlyVolume("/System/Library"), "the sealed system volume")
        XCTAssertFalse(LaunchLocation.isOnReadOnlyVolume(NSTemporaryDirectory()))
        XCTAssertFalse(LaunchLocation.currentBundleNeedsMove(), "the test runner is not an app bundle")
    }

    func testLaunchLocationAlertIsShownOnceThenTheFirstRunSheet() async {
        let notGranted = FullDiskAccessProbe(opener: { _ in EPERM })
        var asked = 0
        let a = AppState(defaults: defaults, probe: notGranted, usesTimer: false)
        a.launchLocationNeedsMove = { true }
        a.presentLaunchLocationAlert = { asked += 1; return .continueAnyway }
        a.launch()
        XCTAssertFalse(a.isFullDiskAccessSheetShown, "the sheet waits for the alert")
        for _ in 0 ..< 20 where asked == 0 { await Task.yield() }
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(a.preferences.launchLocationAlertShown)
        XCTAssertTrue(a.isFullDiskAccessSheetShown, "the first-run sheet follows")

        let b = AppState(defaults: defaults, probe: notGranted, usesTimer: false)
        b.launchLocationNeedsMove = { true }
        b.presentLaunchLocationAlert = { asked += 1; return .continueAnyway }
        b.launch()
        for _ in 0 ..< 5 { await Task.yield() }
        XCTAssertEqual(asked, 1, "one-time: Continue Anyway is remembered")
    }

    // MARK: Zoom transition (P1-19)

    func testZoomTransitionDirectionAndTransform() {
        let t = makeSelectionTree()
        XCTAssertEqual(TreemapZoomTransition.direction(from: 0, to: 1, in: t), .zoomIn)
        XCTAssertEqual(TreemapZoomTransition.direction(from: 4, to: 0, in: t), .zoomOut)
        XCTAssertEqual(TreemapZoomTransition.direction(from: 1, to: 2, in: t), .unrelated)
        XCTAssertEqual(TreemapZoomTransition.direction(from: 1, to: 1, in: t), .unrelated)

        let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let rect = CGRect(x: 300, y: 20, width: 100, height: 50)
        let m = TreemapZoomTransition.transform(from: bounds, to: rect)
        // The layer's corners (relative to its centered anchor) land on the rectangle's corners.
        let affine = CATransform3DGetAffineTransform(m)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        func map(_ p: CGPoint) -> CGPoint {
            let q = CGPoint(x: p.x - center.x, y: p.y - center.y).applying(affine)
            return CGPoint(x: q.x + center.x, y: q.y + center.y)
        }
        XCTAssertEqual(map(CGPoint(x: 0, y: 0)).x, rect.minX, accuracy: 1e-9)
        XCTAssertEqual(map(CGPoint(x: 0, y: 0)).y, rect.minY, accuracy: 1e-9)
        XCTAssertEqual(map(CGPoint(x: 400, y: 200)).x, rect.maxX, accuracy: 1e-9)
        XCTAssertEqual(map(CGPoint(x: 400, y: 200)).y, rect.maxY, accuracy: 1e-9)
        XCTAssertTrue(CATransform3DIsIdentity(TreemapZoomTransition.transform(from: .zero, to: rect)))
    }

    // MARK: Treemap keyboard and VoiceOver

    func testTreemapArrowKeysWalkWhatIsDrawn() {
        // root: A (500: A1 300, a.txt 200), B (400), x.txt (100). IDs: A 1, B 2, x 3, A1 4, a.txt 5.
        let t = makeSelectionTree()
        t.finalize()
        func go(_ m: TreemapKeyboard.Move, _ s: NodeID?, zoom: NodeID = 0) -> NodeID? {
            TreemapKeyboard.target(m, selected: s, zoomRoot: zoom, in: t)
        }
        XCTAssertEqual(go(.firstChild, nil), 1, "nothing selected: the largest item")
        XCTAssertEqual(go(.nextSibling, 1), 2)
        XCTAssertEqual(go(.nextSibling, 2), 3)
        XCTAssertNil(go(.nextSibling, 3), "the smallest has no next")
        XCTAssertNil(go(.previousSibling, 1))
        XCTAssertEqual(go(.previousSibling, 3), 2)
        XCTAssertEqual(go(.firstChild, 1), 4, "largest inside A")
        XCTAssertNil(go(.firstChild, 3), "a file has no children")
        XCTAssertEqual(go(.parent, 4), 1)
        XCTAssertEqual(go(.parent, 1), 0)
        XCTAssertNil(go(.parent, 0))
        XCTAssertNil(go(.parent, 1, zoom: 1), "never above the zoom root")
        XCTAssertEqual(go(.nextSibling, 2, zoom: 1), 4, "outside the zoom root: the zoom root's largest item")
    }

    func testTreemapVoiceOverValueNamesTheSelection() {
        let t = makeSelectionTree()
        let f = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(TreemapAccessibility.value(selected: nil, zoomRoot: 0, in: t, rootName: "Disk", formatter: f),
                       "Showing Disk. Nothing selected.")
        XCTAssertEqual(TreemapAccessibility.value(selected: 4, zoomRoot: 1, in: t, rootName: "Disk", formatter: f),
                       "Showing A. Selected: A1, folder, 300 bytes, 60.0% of A.")
        XCTAssertEqual(TreemapAccessibility.value(selected: 3, zoomRoot: 0, in: t, rootName: "Disk", formatter: f),
                       "Showing Disk. Selected: x.txt, 100 bytes, 10.0% of Disk.")
    }

    // MARK: Pane focus

    func testTabCyclesThroughThePanes() {
        XCTAssertEqual(PaneFocus.next(from: nil, count: 3, backwards: false), 0)
        XCTAssertEqual(PaneFocus.next(from: nil, count: 3, backwards: true), 2)
        XCTAssertEqual(PaneFocus.next(from: 0, count: 3, backwards: false), 1)
        XCTAssertEqual(PaneFocus.next(from: 2, count: 3, backwards: false), 0, "wraps")
        XCTAssertEqual(PaneFocus.next(from: 0, count: 3, backwards: true), 2, "wraps backwards")
        XCTAssertNil(PaneFocus.next(from: nil, count: 0, backwards: false))
    }

    // MARK: About

    func testAboutCreditsLinkTheDownloadPage() {
        let credits = AboutPanel.credits()
        var found: URL?
        credits.enumerateAttribute(.link, in: NSRange(location: 0, length: credits.length)) { v, _, _ in
            if let u = v as? URL { found = u }
        }
        XCTAssertEqual(found, AboutPanel.websiteURL)
        XCTAssertTrue(credits.string.contains("WinDirStat"))
    }
}
