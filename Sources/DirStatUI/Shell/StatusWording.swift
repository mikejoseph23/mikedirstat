import Foundation

/// One inaccessible-folder note for the status bar (P1-33, P2-07).
public struct InaccessibleNote: Sendable, Equatable, Identifiable {
    public enum Cause: Sendable, Equatable {
        /// `EPERM` while Full Disk Access is missing (or unknown).
        case needsFullDiskAccess
        /// `EPERM` while Full Disk Access is granted: system data vaults and SIP.
        case protectedByMacOS
        /// `EACCES`: POSIX permissions.
        case otherOwners
        /// Any other errno.
        case unreadable
    }

    public let cause: Cause
    public let count: Int
    public let text: String
    public let help: String
    /// True when the note offers the Grant Access link (only when access is missing).
    public let offersGrantAccess: Bool

    public var id: String { "\(cause)" }
}

/// Status bar wording, kept apart from the views so it can be tested.
public enum StatusWording {
    /// The inaccessible counts split by cause. Privacy-protected folders offer Grant Access
    /// only when the probe says access is missing; when it is granted they are "protected by
    /// macOS" with no link (P2-07). POSIX-permission folders never offer an action (P1-33).
    public static func inaccessibleNotes(privacy: Int, permissions: Int, other: Int,
                                         access: FullDiskAccessStatus) -> [InaccessibleNote] {
        var notes: [InaccessibleNote] = []
        if privacy > 0 {
            switch access {
            case .granted:
                notes.append(InaccessibleNote(
                    cause: .protectedByMacOS, count: privacy,
                    text: "\(folders(privacy)) protected by macOS",
                    help: "System data vaults and locations protected by System Integrity Protection. No app can read them.",
                    offersGrantAccess: false))
            case .notGranted:
                notes.append(InaccessibleNote(
                    cause: .needsFullDiskAccess, count: privacy,
                    text: "\(folders(privacy)) \(privacy == 1 ? "needs" : "need") Full Disk Access",
                    help: "macOS privacy protection kept MikeDirStat out. Grant Full Disk Access in System Settings, relaunch, and rescan.",
                    offersGrantAccess: true))
            case .unknown:
                notes.append(InaccessibleNote(
                    cause: .needsFullDiskAccess, count: privacy,
                    text: "\(folders(privacy)) may need Full Disk Access",
                    help: "macOS privacy protection kept MikeDirStat out. Full Disk Access usually opens them.",
                    offersGrantAccess: true))
            }
        }
        if permissions > 0 {
            notes.append(InaccessibleNote(
                cause: .otherOwners, count: permissions,
                text: "\(folders(permissions)) \(permissions == 1 ? "belongs" : "belong") to other users or the system",
                help: "Their permissions only let their owner in. Full Disk Access does not change that.",
                offersGrantAccess: false))
        }
        if other > 0 {
            notes.append(InaccessibleNote(
                cause: .unreadable, count: other,
                text: "\(folders(other)) could not be read",
                help: "These folders returned an error when opened, such as an I/O error.",
                offersGrantAccess: false))
        }
        return notes
    }

    /// After the first run only a status bar item remains for missing access (P1-32, P1-35):
    /// shown when the probe says access is missing and no inaccessible note already offers
    /// Grant Access.
    public static func showsAccessReminder(access: FullDiskAccessStatus, notes: [InaccessibleNote]) -> Bool {
        !access.isGranted && !notes.contains(where: \.offersGrantAccess)
    }

    public static let accessReminder = "Full Disk Access is off"
    public static let accessReminderHelp = "Some protected folders may be missing from the results, and macOS will ask about each protected folder. Grant Full Disk Access in System Settings, then quit and reopen MikeDirStat."

    static func folders(_ n: Int) -> String {
        n == 1 ? "1 folder" : "\(SizeFormatter(locale: Locale(identifier: "en_US")).count(n)) folders"
    }

    /// "Scanned 14:32, 25 min ago" (P1-49).
    public static func scanAge(scannedAt: Date, now: Date, locale: Locale = .current,
                               timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        let cal = Calendar.current
        let sameDay = cal.isDate(scannedAt, inSameDayAs: now)
        f.dateStyle = sameDay ? .none : .short
        f.timeStyle = .short
        return "Scanned \(f.string(from: scannedAt)), \(age(seconds: now.timeIntervalSince(scannedAt)))"
    }

    /// "just now", "1 min ago", "25 min ago", "3 hr ago", "2 days ago".
    public static func age(seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 60 { return "just now" }
        let m = Int(s / 60)
        if m < 60 { return "\(m) min ago" }
        let h = m / 60
        if h < 24 { return "\(h) hr ago" }
        let d = h / 24
        return d == 1 ? "1 day ago" : "\(d) days ago"
    }

    /// Scan duration: "0.8 s", "42 s", "3 min 05 s", "1 h 02 min".
    public static func duration(_ seconds: Double) -> String {
        if seconds < 10 { return String(format: "%.1f s", seconds) }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        let m = total / 60, s = total % 60
        if m < 60 { return String(format: "%d min %02d s", m, s) }
        return String(format: "%d h %02d min", m / 60, m % 60)
    }

    /// "Scanned 412 GB of 480 GB used" for volume-root scans (P1-40). When the scan counts
    /// more than the volume uses (APFS clones count once per file, clone policy a), "of … used"
    /// would read as an error, so it says "Scanned 42.6 MB, more than the 21.5 MB used".
    public static func volumeCoverage(scanned: UInt64, used: UInt64, formatter: SizeFormatter) -> String {
        if scanned > used {
            return "Scanned \(formatter.string(scanned)), more than the \(formatter.string(used)) used"
        }
        return "Scanned \(formatter.string(scanned)) of \(formatter.string(used)) used"
    }

    /// The tooltip for `volumeCoverage`.
    public static func volumeCoverageHelp(scanned: UInt64, used: UInt64) -> String {
        scanned > used ? volumeOvercountHelp : volumeCoverageHelp
    }

    /// Why a volume-root scan finds less than "used" (P1-40).
    public static let volumeCoverageHelp = """
        The difference is normal. It is usually made of:
        • local Time Machine snapshots and purgeable space,
        • the other volumes in this container, including swap (System/Volumes/VM),
        • folders MikeDirStat could not read.
        """

    /// Why a volume-root scan can find more than "used".
    public static let volumeOvercountHelp = """
        APFS clones (copies that share their blocks with the original) are counted in full for \
        every copy, the way du counts them, so the scanned total can be larger than the space \
        the volume actually uses. Trashing a clone may free less space than its size.
        """

    public static let approximateSizes = "Sizes approximate on this volume"
    public static let approximateSizesHelp = "This file system did not report allocated sizes, so they were estimated from file lengths rounded up to the block size."
}
