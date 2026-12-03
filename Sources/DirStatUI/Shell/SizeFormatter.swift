import DirStatCore
import Foundation

/// Size unit preference (P1-52). Decimal is the default and matches Finder.
public enum SizeUnits: String, Sendable, CaseIterable, Identifiable {
    /// Powers of 1000: KB, MB, GB.
    case decimal
    /// Powers of 1024 with IEC labels: KiB, MiB, GiB.
    case binary

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .decimal:
            return String(localized: "Decimal (1 KB = 1,000 bytes)", bundle: .l10n,
                          comment: "Settings, size units choice: powers of 1,000 with KB, MB, GB.")
        case .binary:
            return String(localized: "Binary (1 KiB = 1,024 bytes)", bundle: .l10n,
                          comment: "Settings, size units choice: powers of 1,024 with KiB, MiB, GiB.")
        }
    }
}

/// The one size formatter every pane uses (P1-52).
///
/// Foundation's `ByteCountFormatter` prints "MB" even in binary mode, so this is a small
/// custom formatter: three significant digits from 1 KB up ("1.50 KB", "12.3 MB", "123 GB"),
/// whole bytes below that ("512 bytes"), "Zero bytes" for zero. A value that would round to
/// 1000 of a unit moves up one unit ("1.00 MB", or "0.98 MiB" in binary), so a size never
/// prints more than three digits before the unit.
///
/// It is a cheap value type: build one per render from `AppState.formatter`, which follows
/// the live preference.
public struct SizeFormatter: Sendable, Equatable {
    public var units: SizeUnits
    /// Decimal separator, from the locale.
    public var decimalSeparator: String
    /// Grouping separator for byte counts below 1 KB and for item counts.
    public var groupingSeparator: String
    /// Formats the numbers inside localized strings ("512 bytes", "12 items").
    public var locale: Locale

    /// Shown for inaccessible and other-volume nodes, which have no real size.
    public static let unavailable = "—"
    /// Shown for zero sizes, including dataless (cloud-only) items.
    public static let zeroBytes = String(localized: "Zero bytes", bundle: .l10n,
                                         comment: "File size of zero, shown in the Size column and elsewhere.")

    // Unit labels and the number-unit pattern are looked up once per run, not per row.
    static let decimalLabels = [
        String(localized: "KB", bundle: .l10n, comment: "Size unit: kilobyte (1,000 bytes)."),
        String(localized: "MB", bundle: .l10n, comment: "Size unit: megabyte (1,000 KB)."),
        String(localized: "GB", bundle: .l10n, comment: "Size unit: gigabyte (1,000 MB)."),
        String(localized: "TB", bundle: .l10n, comment: "Size unit: terabyte (1,000 GB)."),
        String(localized: "PB", bundle: .l10n, comment: "Size unit: petabyte (1,000 TB)."),
        String(localized: "EB", bundle: .l10n, comment: "Size unit: exabyte (1,000 PB)."),
    ]
    static let binaryLabels = [
        String(localized: "KiB", bundle: .l10n, comment: "Size unit: kibibyte (1,024 bytes, IEC label)."),
        String(localized: "MiB", bundle: .l10n, comment: "Size unit: mebibyte (1,024 KiB, IEC label)."),
        String(localized: "GiB", bundle: .l10n, comment: "Size unit: gibibyte (1,024 MiB, IEC label)."),
        String(localized: "TiB", bundle: .l10n, comment: "Size unit: tebibyte (1,024 GiB, IEC label)."),
        String(localized: "PiB", bundle: .l10n, comment: "Size unit: pebibyte (1,024 TiB, IEC label)."),
        String(localized: "EiB", bundle: .l10n, comment: "Size unit: exbibyte (1,024 PiB, IEC label)."),
    ]
    /// "1.50 KB": the number, then the unit.
    static let numberUnitPattern = String(
        localized: "%1$@ %2$@", bundle: .l10n,
        comment: "File size such as 1.50 KB. %1$@ is the number, %2$@ the unit (KB, MiB, ...). Reorder or change the space if needed.")
    private static let numberUnitIsDefault = numberUnitPattern == "%1$@ %2$@"

    public init(units: SizeUnits = .decimal, locale: Locale = .current) {
        self.units = units
        self.locale = locale
        decimalSeparator = locale.decimalSeparator ?? "."
        groupingSeparator = locale.groupingSeparator ?? ","
    }

    /// Formats a byte count.
    public func string(_ bytes: UInt64) -> String {
        if bytes == 0 { return SizeFormatter.zeroBytes }
        let base: Double = units == .decimal ? 1000 : 1024
        let labels = units == .decimal ? SizeFormatter.decimalLabels : SizeFormatter.binaryLabels
        if Double(bytes) < 1000 && bytes < UInt64(base) {
            return String(localized: "\(Int(bytes)) bytes", bundle: .l10n, locale: locale,
                          comment: "File size below 1 KB. %lld is the number of bytes (plural).")
        }
        var value = Double(bytes)
        var unit = -1
        repeat {
            value /= base
            unit += 1
        } while value >= 1000 && unit < labels.count - 1
        var digits = fractionDigits(for: value)
        var rounded = round(value, digits)
        if rounded >= 1000 && unit < labels.count - 1 {
            value /= base
            unit += 1
            digits = fractionDigits(for: value)
            rounded = round(value, digits)
        } else if digits > 0 && rounded >= pow(10, Double(3 - digits)) {
            // 9.996 rounds to 10.00: show it as 10.0.
            digits -= 1
            rounded = round(value, digits)
        }
        let num = number(rounded, digits)
        if SizeFormatter.numberUnitIsDefault { return num + " " + labels[unit] }
        return String(format: SizeFormatter.numberUnitPattern, num, labels[unit])
    }

    /// Formats a signed byte delta with an explicit sign ("+1.20 GB", "−512 bytes").
    public func string(delta: Int64) -> String {
        if delta == 0 { return SizeFormatter.zeroBytes }
        return (delta > 0 ? "+" : "−") + string(delta.magnitude)
    }

    /// The Size column text for a node, with the placeholders of P1-52: `—` for inaccessible
    /// and other-volume nodes, "Zero bytes" for dataless items, otherwise the display size
    /// (`FileTree.allocatedSize`, so a non-owner hard link shows its group's size).
    public func string(for node: NodeID, in tree: FileTree) -> String {
        switch SizeFormatter.placeholder(for: tree.nodeFlags(node)) {
        case .unavailable: return SizeFormatter.unavailable
        case .zero: return SizeFormatter.zeroBytes
        case nil: return string(tree.allocatedSize(node))
        }
    }

    public enum Placeholder: Sendable, Equatable {
        /// `—`: inaccessible or another volume.
        case unavailable
        /// "Zero bytes": dataless (cloud-only) file or folder.
        case zero
    }

    /// Which placeholder, if any, replaces a node's size.
    public static func placeholder(for flags: NodeFlags) -> Placeholder? {
        if flags.contains(.inaccessible) || flags.contains(.mountPoint) { return .unavailable }
        if flags.contains(.dataless) { return .zero }
        return nil
    }

    /// Item counts with grouping ("1,234,567").
    public func count(_ n: Int) -> String {
        let s = String(n.magnitude)
        var out = ""
        for (i, ch) in s.enumerated() {
            if i > 0 && (s.count - i) % 3 == 0 { out += groupingSeparator }
            out.append(ch)
        }
        return n < 0 ? "−" + out : out
    }

    /// "1 item", "12 items".
    public func items(_ n: Int) -> String {
        let s = String(localized: "\(n) items", bundle: .l10n, locale: locale,
                       comment: "Number of files and folders. %lld is the count (plural).")
        // A locale without grouping in its number style (en_US_POSIX) prints "2000": show the
        // grouped count the rest of the formatter uses.
        let plain = String(n), grouped = count(n)
        if plain != grouped, !s.contains(grouped), let r = s.range(of: plain) {
            return s.replacingCharacters(in: r, with: grouped)
        }
        return s
    }

    // MARK: Helpers

    private func fractionDigits(for value: Double) -> Int {
        value < 10 ? 2 : value < 100 ? 1 : 0
    }

    private func round(_ v: Double, _ digits: Int) -> Double {
        let m = pow(10, Double(digits))
        return (v * m).rounded() / m
    }

    private func number(_ v: Double, _ digits: Int) -> String {
        let m = Int((v * pow(10, Double(digits))).rounded())
        if digits == 0 { return String(m) }
        let p = Int(pow(10, Double(digits)))
        let frac = String(m % p)
        return String(m / p) + decimalSeparator + String(repeating: "0", count: digits - frac.count) + frac
    }
}
