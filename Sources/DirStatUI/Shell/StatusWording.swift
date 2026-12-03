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
                    text: String(localized: "\(privacy) folders protected by macOS", bundle: .l10n,
                                 comment: "Status bar note. %lld is the number of folders (plural) macOS keeps every app out of."),
                    help: String(localized: "System data vaults and locations protected by System Integrity Protection. No app can read them.",
                                 bundle: .l10n, comment: "Tooltip for the status bar note about folders protected by macOS."),
                    offersGrantAccess: false))
            case .notGranted:
                notes.append(InaccessibleNote(
                    cause: .needsFullDiskAccess, count: privacy,
                    text: String(localized: "\(privacy) folders need Full Disk Access", bundle: .l10n,
                                 comment: "Status bar note. %lld is the number of folders (plural) that could not be read without Full Disk Access."),
                    help: String(localized: "macOS privacy protection kept MikeDirStat out. Grant Full Disk Access in System Settings, relaunch, and rescan.",
                                 bundle: .l10n, comment: "Tooltip for the status bar note about folders that need Full Disk Access."),
                    offersGrantAccess: true))
            case .unknown:
                notes.append(InaccessibleNote(
                    cause: .needsFullDiskAccess, count: privacy,
                    text: String(localized: "\(privacy) folders may need Full Disk Access", bundle: .l10n,
                                 comment: "Status bar note when the app cannot tell whether it has Full Disk Access. %lld is the number of folders (plural)."),
                    help: String(localized: "macOS privacy protection kept MikeDirStat out. Full Disk Access usually opens them.",
                                 bundle: .l10n, comment: "Tooltip for the status bar note about folders that may need Full Disk Access."),
                    offersGrantAccess: true))
            }
        }
        if permissions > 0 {
            notes.append(InaccessibleNote(
                cause: .otherOwners, count: permissions,
                text: String(localized: "\(permissions) folders belong to other users or the system", bundle: .l10n,
                             comment: "Status bar note. %lld is the number of folders (plural) whose permissions keep this user out."),
                help: String(localized: "Their permissions only let their owner in. Full Disk Access does not change that.",
                             bundle: .l10n, comment: "Tooltip for the status bar note about folders that belong to other users."),
                offersGrantAccess: false))
        }
        if other > 0 {
            notes.append(InaccessibleNote(
                cause: .unreadable, count: other,
                text: String(localized: "\(other) folders could not be read", bundle: .l10n,
                             comment: "Status bar note. %lld is the number of folders (plural) that returned an error when opened."),
                help: String(localized: "These folders returned an error when opened, such as an I/O error.",
                             bundle: .l10n, comment: "Tooltip for the status bar note about folders that could not be read."),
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

    public static let accessReminder = String(localized: "Full Disk Access is off", bundle: .l10n,
                                              comment: "Status bar item shown when the app lacks Full Disk Access.")
    public static let accessReminderHelp = String(
        localized: "Some protected folders may be missing from the results, and macOS will ask about each protected folder. Grant Full Disk Access in System Settings, then quit and reopen MikeDirStat.",
        bundle: .l10n, comment: "Tooltip for the Full Disk Access is off status bar item.")

    /// "1 folder", "12 folders".
    static func folders(_ n: Int) -> String {
        String(localized: "\(n) folders", bundle: .l10n, comment: "Number of folders. %lld is the count (plural).")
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
        let time = f.string(from: scannedAt), ago = age(seconds: now.timeIntervalSince(scannedAt))
        return String(localized: "Scanned \(time), \(ago)", bundle: .l10n,
                      comment: "Status bar. First %@ is the scan time (or date and time), second how long ago, such as 25 min ago.")
    }

    /// "just now", "1 min ago", "25 min ago", "3 hr ago", "2 days ago".
    public static func age(seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 60 { return String(localized: "just now", bundle: .l10n, comment: "Scan age under a minute, as in Scanned 14:32, just now.") }
        let m = Int(s / 60)
        if m < 60 { return String(localized: "\(m) min ago", bundle: .l10n, comment: "Scan age. %lld is minutes (abbreviated unit).") }
        let h = m / 60
        if h < 24 { return String(localized: "\(h) hr ago", bundle: .l10n, comment: "Scan age. %lld is hours (abbreviated unit).") }
        let d = h / 24
        return String(localized: "\(d) days ago", bundle: .l10n, comment: "Scan age. %lld is the number of days (plural).")
    }

    /// Scan duration: "0.8 s", "42 s", "3 min 05 s", "1 h 02 min".
    public static func duration(_ seconds: Double) -> String {
        if seconds < 10 {
            return String(localized: "\(seconds, specifier: "%.1f") s", bundle: .l10n,
                          comment: "Scan duration under 10 seconds, such as 0.8 s. s is the abbreviation for seconds.")
        }
        let total = Int(seconds.rounded())
        if total < 60 {
            return String(localized: "\(total) s", bundle: .l10n,
                          comment: "Scan duration in seconds, such as 42 s. s is the abbreviation for seconds.")
        }
        let m = total / 60, s = total % 60
        if m < 60 {
            return String(localized: "\(m) min \(s, specifier: "%02lld") s", bundle: .l10n,
                          comment: "Scan duration, such as 3 min 05 s. First number minutes, second seconds (two digits).")
        }
        let h = m / 60, mm = m % 60
        return String(localized: "\(h) h \(mm, specifier: "%02lld") min", bundle: .l10n,
                      comment: "Scan duration, such as 1 h 02 min. First number hours, second minutes (two digits).")
    }

    /// "Scanned 412 GB of 480 GB used" for volume-root scans (P1-40). When the scan counts
    /// more than the volume uses (APFS clones count once per file, clone policy a), "of … used"
    /// would read as an error, so it says "Scanned 42.6 MB, more than the 21.5 MB used".
    public static func volumeCoverage(scanned: UInt64, used: UInt64, formatter: SizeFormatter) -> String {
        let s = formatter.string(scanned), u = formatter.string(used)
        if scanned > used {
            return String(localized: "Scanned \(s), more than the \(u) used", bundle: .l10n,
                          comment: "Status bar, volume scan. First %@ is the size scanned, second the volume's used space.")
        }
        return String(localized: "Scanned \(s) of \(u) used", bundle: .l10n,
                      comment: "Status bar, volume scan. First %@ is the size scanned, second the volume's used space.")
    }

    /// The tooltip for `volumeCoverage`.
    public static func volumeCoverageHelp(scanned: UInt64, used: UInt64) -> String {
        scanned > used ? volumeOvercountHelp : volumeCoverageHelp
    }

    /// Why a volume-root scan finds less than "used" (P1-40).
    public static let volumeCoverageHelp = String(localized: """
        The difference is normal. It is usually made of:
        • local Time Machine snapshots and purgeable space,
        • the other volumes in this container, including swap (System/Volumes/VM),
        • folders MikeDirStat could not read.
        """, bundle: .l10n, comment: "Tooltip for the Scanned X of Y used status bar text. Keep the line breaks and bullets.")

    /// Why a volume-root scan can find more than "used".
    public static let volumeOvercountHelp = String(localized: """
        APFS clones (copies that share their blocks with the original) are counted in full for \
        every copy, the way du counts them, so the scanned total can be larger than the space \
        the volume actually uses. Trashing a clone may free less space than its size.
        """, bundle: .l10n, comment: "Tooltip for the Scanned X, more than the Y used status bar text. du is the Unix command; do not translate it.")

    public static let approximateSizes = String(localized: "Sizes approximate on this volume", bundle: .l10n,
                                                comment: "Status bar note for file systems that do not report allocated sizes.")
    public static let approximateSizesHelp = String(
        localized: "This file system did not report allocated sizes, so they were estimated from file lengths rounded up to the block size.",
        bundle: .l10n, comment: "Tooltip for the Sizes approximate on this volume status bar note.")
}
