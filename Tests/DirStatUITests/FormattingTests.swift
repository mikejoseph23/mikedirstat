import Darwin
import DirStatCore
import XCTest
@testable import DirStatUI

final class SizeFormatterTests: XCTestCase {
    let dec = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US_POSIX"))
    let bin = SizeFormatter(units: .binary, locale: Locale(identifier: "en_US_POSIX"))

    func testDecimal() {
        XCTAssertEqual(dec.string(0), "Zero bytes")
        XCTAssertEqual(dec.string(1), "1 byte")
        XCTAssertEqual(dec.string(999), "999 bytes")
        XCTAssertEqual(dec.string(1000), "1.00 KB")
        XCTAssertEqual(dec.string(1500), "1.50 KB")
        XCTAssertEqual(dec.string(12_345), "12.3 KB")
        XCTAssertEqual(dec.string(123_456), "123 KB")
        XCTAssertEqual(dec.string(12_345_678), "12.3 MB")
        XCTAssertEqual(dec.string(1_500_000_000), "1.50 GB")
        XCTAssertEqual(dec.string(123_456_789_012), "123 GB")
        XCTAssertEqual(dec.string(2_000_000_000_000), "2.00 TB")
    }

    func testDecimalRoundingCarries() {
        XCTAssertEqual(dec.string(999_999), "1.00 MB", "never four digits before the unit")
        XCTAssertEqual(dec.string(999_499), "999 KB")
        XCTAssertEqual(dec.string(9_996), "10.0 KB")
        XCTAssertEqual(dec.string(99_960), "100 KB")
    }

    func testBinaryUsesIECLabels() {
        XCTAssertEqual(bin.string(0), "Zero bytes")
        XCTAssertEqual(bin.string(999), "999 bytes")
        XCTAssertEqual(bin.string(1024), "1.00 KiB")
        XCTAssertEqual(bin.string(1536), "1.50 KiB")
        XCTAssertEqual(bin.string(1_048_576), "1.00 MiB")
        XCTAssertEqual(bin.string(5 * 1_073_741_824), "5.00 GiB")
        XCTAssertEqual(bin.string(1_099_511_627_776), "1.00 TiB")
        // 1023.4 KiB would print four digits: it moves up a unit.
        XCTAssertEqual(bin.string(1_048_000), "1.00 MiB")
        XCTAssertEqual(bin.string(1010), "0.99 KiB")
        for v: UInt64 in [5_000, 7_340_032, 9_000_000_000] {
            XCTAssertFalse(bin.string(v).contains("MB") || bin.string(v).contains("GB") || bin.string(v).contains(" KB"),
                           "binary mode never prints decimal labels: \(bin.string(v))")
        }
    }

    func testLocaleDecimalSeparator() {
        let de = SizeFormatter(units: .decimal, locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(de.string(1_500_000), "1,50 MB")
        XCTAssertEqual(de.count(1_234_567), "1.234.567")
    }

    func testCountsAndDelta() {
        XCTAssertEqual(dec.count(0), "0")
        XCTAssertEqual(dec.count(999), "999")
        XCTAssertEqual(dec.count(1_234_567), "1,234,567")
        XCTAssertEqual(dec.items(1), "1 item")
        XCTAssertEqual(dec.items(2_000), "2,000 items")
        XCTAssertEqual(dec.string(delta: 1_500), "+1.50 KB")
        XCTAssertEqual(dec.string(delta: -512), "−512 bytes")
    }

    func testPlaceholders() {
        XCTAssertEqual(SizeFormatter.placeholder(for: [.directory, .inaccessible]), .unavailable)
        XCTAssertEqual(SizeFormatter.placeholder(for: [.directory, .mountPoint]), .unavailable)
        XCTAssertEqual(SizeFormatter.placeholder(for: [.dataless]), .zero)
        XCTAssertEqual(SizeFormatter.placeholder(for: [.directory, .dataless]), .zero)
        XCTAssertNil(SizeFormatter.placeholder(for: [.directory, .incomplete]))
        XCTAssertNil(SizeFormatter.placeholder(for: []))
    }

    func testNodeStrings() {
        let t = FileTree(rootName: "r", extensions: ["(no extension)", "txt"], reserveNodes: 16)
        t.beginChildren(of: 0)
        let locked = t.appendChild(name: Array("locked".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0, flags: .inaccessible)
        let mount = t.appendChild(name: Array("Volume".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0, flags: .mountPoint)
        let cloud = t.appendChild(name: Array("big.txt".utf8), isDirectory: false, size: 0, ext: 1, mtime: 0,
                                  logical: 5_000_000, flags: .dataless)
        let plain = t.appendChild(name: Array("a.txt".utf8), isDirectory: false, size: 4096, ext: 1, mtime: 0)
        t.endChildren()
        XCTAssertEqual(dec.string(for: locked, in: t), "—")
        XCTAssertEqual(dec.string(for: mount, in: t), "—")
        XCTAssertEqual(dec.string(for: cloud, in: t), "Zero bytes")
        XCTAssertEqual(dec.string(for: plain, in: t), "4.10 KB")
        XCTAssertEqual(bin.string(for: plain, in: t), "4.00 KiB")
    }
}

final class StatusWordingTests: XCTestCase {
    func testPrivacyWithoutAccessOffersGrant() {
        let notes = StatusWording.inaccessibleNotes(privacy: 3, permissions: 0, other: 0, access: .notGranted)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes[0].text, "3 folders need Full Disk Access")
        XCTAssertTrue(notes[0].offersGrantAccess)
        let one = StatusWording.inaccessibleNotes(privacy: 1, permissions: 0, other: 0, access: .notGranted)
        XCTAssertEqual(one[0].text, "1 folder needs Full Disk Access")
    }

    func testUnknownAccessIsWordedSoftly() {
        let notes = StatusWording.inaccessibleNotes(privacy: 2, permissions: 0, other: 0, access: .unknown)
        XCTAssertEqual(notes[0].text, "2 folders may need Full Disk Access")
        XCTAssertTrue(notes[0].offersGrantAccess)
    }

    func testPrivacyWithAccessGrantedIsProtectedByMacOS() {
        // P2-07: no Grant Access link when access is already granted.
        let notes = StatusWording.inaccessibleNotes(privacy: 4, permissions: 0, other: 0, access: .granted)
        XCTAssertEqual(notes[0].cause, .protectedByMacOS)
        XCTAssertEqual(notes[0].text, "4 folders protected by macOS")
        XCTAssertFalse(notes[0].offersGrantAccess)
    }

    func testPermissionsNeverOfferAnAction() {
        for access in [FullDiskAccessStatus.granted, .notGranted, .unknown] {
            let notes = StatusWording.inaccessibleNotes(privacy: 0, permissions: 12, other: 0, access: access)
            XCTAssertEqual(notes.count, 1)
            XCTAssertEqual(notes[0].text, "12 folders belong to other users or the system")
            XCTAssertFalse(notes[0].offersGrantAccess)
        }
    }

    func testCausesAreSeparate() {
        let notes = StatusWording.inaccessibleNotes(privacy: 2, permissions: 1, other: 1_500, access: .notGranted)
        XCTAssertEqual(notes.map(\.cause), [.needsFullDiskAccess, .otherOwners, .unreadable])
        XCTAssertEqual(notes[1].text, "1 folder belongs to other users or the system")
        XCTAssertEqual(notes[2].text, "1,500 folders could not be read")
        XCTAssertTrue(StatusWording.inaccessibleNotes(privacy: 0, permissions: 0, other: 0, access: .notGranted).isEmpty)
    }

    func testAccessReminderOnlyWhenNoGrantLinkIsShown() {
        XCTAssertFalse(StatusWording.showsAccessReminder(access: .granted, notes: []))
        XCTAssertTrue(StatusWording.showsAccessReminder(access: .notGranted, notes: []))
        XCTAssertTrue(StatusWording.showsAccessReminder(access: .unknown, notes: []))
        let withLink = StatusWording.inaccessibleNotes(privacy: 1, permissions: 0, other: 0, access: .notGranted)
        XCTAssertFalse(StatusWording.showsAccessReminder(access: .notGranted, notes: withLink))
        let noLink = StatusWording.inaccessibleNotes(privacy: 0, permissions: 3, other: 0, access: .notGranted)
        XCTAssertTrue(StatusWording.showsAccessReminder(access: .notGranted, notes: noLink))
    }

    func testAgeAndDuration() {
        XCTAssertEqual(StatusWording.age(seconds: 5), "just now")
        XCTAssertEqual(StatusWording.age(seconds: 60), "1 min ago")
        XCTAssertEqual(StatusWording.age(seconds: 25 * 60 + 10), "25 min ago")
        XCTAssertEqual(StatusWording.age(seconds: 3 * 3600), "3 hr ago")
        XCTAssertEqual(StatusWording.age(seconds: 26 * 3600), "1 day ago")
        XCTAssertEqual(StatusWording.age(seconds: 72 * 3600), "3 days ago")
        XCTAssertEqual(StatusWording.duration(0.84), "0.8 s")
        XCTAssertEqual(StatusWording.duration(42.4), "42 s")
        XCTAssertEqual(StatusWording.duration(185), "3 min 05 s")
        XCTAssertEqual(StatusWording.duration(3720), "1 h 02 min")
    }

    func testScanAgeLine() {
        let tz = TimeZone(identifier: "UTC")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let scanned = cal.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 14, minute: 32))!
        let line = StatusWording.scanAge(scannedAt: scanned, now: scanned.addingTimeInterval(25 * 60),
                                         locale: Locale(identifier: "en_GB"), timeZone: tz)
        XCTAssertEqual(line, "Scanned 14:32, 25 min ago")
    }

    func testVolumeCoverage() {
        let f = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US_POSIX"))
        XCTAssertEqual(StatusWording.volumeCoverage(scanned: 412_000_000_000, used: 480_000_000_000, formatter: f),
                       "Scanned 412 GB of 480 GB used")
        XCTAssertEqual(StatusWording.volumeCoverageHelp(scanned: 1, used: 2), StatusWording.volumeCoverageHelp)
    }

    /// Clones count once per file, so a clone-heavy volume can scan larger than it uses: the
    /// line must not read "Scanned X of Y used" with X greater than Y.
    func testVolumeCoverageWhenClonesPushTheScanAboveUsed() {
        let f = SizeFormatter(units: .decimal, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(StatusWording.volumeCoverage(scanned: 42_600_000, used: 21_500_000, formatter: f),
                       "Scanned 42.6 MB, more than the 21.5 MB used")
        XCTAssertEqual(StatusWording.volumeCoverageHelp(scanned: 42_600_000, used: 21_500_000),
                       StatusWording.volumeOvercountHelp)
        XCTAssertTrue(StatusWording.volumeOvercountHelp.contains("clones"))
        XCTAssertEqual(StatusWording.volumeCoverage(scanned: 5, used: 5, formatter: f), "Scanned 5 bytes of 5 bytes used")
    }
}

final class FullDiskAccessProbeTests: XCTestCase {
    func testClassification() {
        XCTAssertEqual(FullDiskAccessProbe.classify([0]), .granted)
        XCTAssertEqual(FullDiskAccessProbe.classify([EPERM]), .notGranted)
        XCTAssertEqual(FullDiskAccessProbe.classify([EPERM, 0]), .notGranted, "the first decisive probe wins")
        XCTAssertEqual(FullDiskAccessProbe.classify([ENOENT, 0]), .granted, "falls through to the second probe")
        XCTAssertEqual(FullDiskAccessProbe.classify([ENOENT, EPERM]), .notGranted)
        XCTAssertEqual(FullDiskAccessProbe.classify([ENOENT, EIO]), .unknown)
        XCTAssertEqual(FullDiskAccessProbe.classify([EACCES]), .unknown, "only EPERM means privacy protection")
        XCTAssertEqual(FullDiskAccessProbe.classify([]), .unknown)
    }

    func testInjectedOpenerAndProbeOrder() {
        let seen = LockedList()
        let probe = FullDiskAccessProbe(paths: ["/tcc", "/safari"]) { path in
            seen.append(path)
            return path == "/tcc" ? ENOENT : EPERM
        }
        XCTAssertEqual(probe.run(), .notGranted)
        XCTAssertEqual(seen.items, ["/tcc", "/safari"])
        XCTAssertFalse(probe.run().isGranted)
    }

    func testDefaultPathsAreTheTCCDatabaseThenSafari() {
        let paths = FullDiskAccessProbe.defaultPaths
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(paths[0].hasSuffix("/Library/Application Support/com.apple.TCC/TCC.db"))
        XCTAssertTrue(paths[1].hasSuffix("/Library/Safari"))
    }

    func testRealOpenerClassifiesErrors() {
        XCTAssertEqual(FullDiskAccessProbe.openAndClose("/nonexistent-\(UUID().uuidString)"), ENOENT)
        XCTAssertEqual(FullDiskAccessProbe.openAndClose(NSTemporaryDirectory()), 0)
    }
}

final class LockedList: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func append(_ s: String) { lock.withLock { list.append(s) } }
    var items: [String] { lock.withLock { list } }
}

final class EscapeRoutingTests: XCTestCase {
    func testOrder() {
        XCTAssertEqual(EscapeRouter.route(quickLookOpen: true, overlayOpen: true, highlightSet: true), .closeQuickLook)
        XCTAssertEqual(EscapeRouter.route(quickLookOpen: false, overlayOpen: true, highlightSet: true), .dismissNewScanOverlay)
        XCTAssertEqual(EscapeRouter.route(quickLookOpen: false, overlayOpen: false, highlightSet: true), .clearHighlight)
        XCTAssertEqual(EscapeRouter.route(quickLookOpen: false, overlayOpen: false, highlightSet: false), .none)
    }
}

final class ScanMonitoringTests: XCTestCase {
    func testVolumeFractionClampsAt99Percent() {
        XCTAssertNil(ProgressFraction.fraction(bytesScanned: 10, volumeUsedBytes: nil), "folder scans stay indeterminate")
        XCTAssertNil(ProgressFraction.fraction(bytesScanned: 10, volumeUsedBytes: 0))
        XCTAssertEqual(ProgressFraction.fraction(bytesScanned: 0, volumeUsedBytes: 100), 0)
        XCTAssertEqual(ProgressFraction.fraction(bytesScanned: 50, volumeUsedBytes: 100), 0.5)
        XCTAssertEqual(ProgressFraction.fraction(bytesScanned: 99, volumeUsedBytes: 100), 0.99)
        XCTAssertEqual(ProgressFraction.fraction(bytesScanned: 100, volumeUsedBytes: 100), 0.99)
        XCTAssertEqual(ProgressFraction.fraction(bytesScanned: 250, volumeUsedBytes: 100), 0.99)
    }

    func testStallWatchdog() {
        var w = StallWatchdog()
        var p = ProgressSnapshot()
        p.items = 10
        XCTAssertFalse(w.observe(p, now: 0))
        XCTAssertFalse(w.observe(p, now: 9.9))
        XCTAssertFalse(w.isStalled)
        XCTAssertTrue(w.observe(p, now: 10), "no counter moved for 10 s")
        XCTAssertTrue(w.isStalled)
        XCTAssertFalse(w.observe(p, now: 30), "still stalled: no change reported")
        p.bytes = 1
        XCTAssertTrue(w.observe(p, now: 31))
        XCTAssertFalse(w.isStalled)
        p.inaccessiblePrivacy = 1
        _ = w.observe(p, now: 45)
        XCTAssertFalse(w.isStalled, "an error is movement too")
        XCTAssertTrue(w.observe(p, now: 55.5))
    }

    func testVolumeListFilter() {
        func v(_ path: String, _ name: String, browsable: Bool = true, network: Bool = false, internalDisk: Bool = false) -> VolumeInfo {
            VolumeInfo(path: path, name: name, totalBytes: network ? nil : 1000, availableBytes: network ? nil : 400,
                       isNetwork: network, isRemovable: false, isInternal: internalDisk, isBrowsable: browsable)
        }
        let list = VolumeInfo.listable([
            v("/Volumes/USB", "USB"), v("/System/Volumes/Preboot", "Preboot"), v("/System/Volumes/VM", "VM"),
            v("/System/Volumes/Data", "Data", browsable: false), v("/", "Macintosh HD", internalDisk: true),
            v("/Volumes/Share", "Share", network: true), v("/Volumes/Recovery", "Recovery", browsable: false),
            v("/Volumes/Archive", "Archive"),
        ])
        XCTAssertEqual(list.map(\.name), ["Macintosh HD", "Archive", "USB", "Share"])
        XCTAssertNil(list.last?.usedFraction, "network volume with unknown capacity: no bar")
        XCTAssertEqual(list.first?.usedBytes, 600)
        XCTAssertEqual(list.first?.usedFraction, 0.6)
    }
}

// Milestone 9 additions: gaps found when mapping the testing items to the existing tests.

extension EscapeRoutingTests {
    /// Every combination of the three inputs (P2-14): the first open thing wins, Escape never
    /// does anything else, and a state with nothing open leaves the key alone.
    func testEveryCombination() {
        for ql in [false, true] {
            for overlay in [false, true] {
                for highlight in [false, true] {
                    let expected: EscapeAction = ql ? .closeQuickLook : overlay ? .dismissNewScanOverlay
                        : highlight ? .clearHighlight : .none
                    XCTAssertEqual(EscapeRouter.route(quickLookOpen: ql, overlayOpen: overlay, highlightSet: highlight), expected,
                                   "ql=\(ql) overlay=\(overlay) highlight=\(highlight)")
                }
            }
        }
    }
}

extension StatusWordingTests {
    /// The status bar and the tree agree for every cause and every probe result (P1-31, P1-33, P2-07).
    func testWordingMatrixForCauseAndProbeResult() {
        let accesses: [FullDiskAccessStatus] = [.granted, .notGranted, .unknown]
        for access in accesses {
            // Privacy: the grant link follows the probe, never the folder count.
            let privacy = StatusWording.inaccessibleNotes(privacy: 2, permissions: 0, other: 0, access: access)
            XCTAssertEqual(privacy.count, 1)
            XCTAssertEqual(privacy[0].offersGrantAccess, !access.isGranted, "\(access)")
            let treeNote = TreeRowFormat.inaccessibleNote(.privacy, access: access)
            switch access {
            case .granted:
                XCTAssertEqual(privacy[0].text, "2 folders protected by macOS")
                XCTAssertEqual(treeNote, "Protected by macOS")
            case .notGranted:
                XCTAssertEqual(privacy[0].text, "2 folders need Full Disk Access")
                XCTAssertEqual(treeNote, "Needs Full Disk Access")
            case .unknown:
                XCTAssertEqual(privacy[0].text, "2 folders may need Full Disk Access")
                XCTAssertEqual(treeNote, "May need Full Disk Access")
            }
            // Other owners and unreadable folders ignore the probe entirely.
            XCTAssertEqual(TreeRowFormat.inaccessibleNote(.permissions, access: access), "No permission")
            XCTAssertEqual(TreeRowFormat.inaccessibleNote(.other(EIO), access: access), "Could not be read")
            let rest = StatusWording.inaccessibleNotes(privacy: 0, permissions: 1, other: 1, access: access)
            XCTAssertEqual(rest.map(\.offersGrantAccess), [false, false])
            // The privacy tooltip only promises Full Disk Access help when access is missing.
            let tip = TreeRowFormat.inaccessibleTooltip(.privacy, access: access)
            XCTAssertEqual(tip.contains("Full Disk Access"), !access.isGranted, "\(access): \(tip)")
        }
        XCTAssertTrue(TreeRowFormat.inaccessibleTooltip(.permissions, access: .granted).contains("another user"))
        XCTAssertTrue(TreeRowFormat.inaccessibleTooltip(.other(EIO), access: .granted).contains("could not be read"))
    }

    func testAllThreeCausesTogetherKeepTheirOrderAndLinks() {
        for access in [FullDiskAccessStatus.granted, .notGranted, .unknown] {
            let notes = StatusWording.inaccessibleNotes(privacy: 1, permissions: 1, other: 1, access: access)
            XCTAssertEqual(notes.count, 3)
            XCTAssertEqual(notes.filter(\.offersGrantAccess).count, access.isGranted ? 0 : 1)
        }
    }
}

extension FullDiskAccessProbeTests {
    func testStatusFlags() {
        XCTAssertTrue(FullDiskAccessStatus.granted.isGranted)
        XCTAssertFalse(FullDiskAccessStatus.notGranted.isGranted)
        XCTAssertFalse(FullDiskAccessStatus.unknown.isGranted, "unknown is not treated as granted")
    }
}
