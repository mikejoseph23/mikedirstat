import DirStatCore
import Foundation
import UniformTypeIdentifiers

/// One row of the extension list: an extension with at least one visible regular file.
struct ExtensionRow: Equatable, Sendable {
    /// Extension ID in the tree's `ExtensionTable` (0 is "(no extension)").
    let ext: UInt16
    /// Raw extension name, lowercased ("" for no extension).
    let name: String
    let bytes: UInt64
    let files: UInt64
    /// Frozen palette slot from `ExtensionStats.paletteSlot` (`paletteSlotCount` is "other").
    let slot: UInt8
    /// Swatch color, RGB 0...255, taken from the treemap palette so both always agree.
    let color: SIMD3<Float>

    /// "Extension" column text: ".jpg", or "(no extension)" (localized; `ExtensionTable.noExtensionName`
    /// stays English for the `mds` CLI). Display only: sorting, selection and type-select use `name` and `ext`.
    var displayName: String { ext == ExtensionTable.none || name.isEmpty ? ExtensionRow.noExtensionLabel : "." + name }

    static let noExtensionLabel = String(localized: "(no extension)", bundle: .l10n,
                                         comment: "Extension list row for files whose name has no extension.")

    /// True when the extension has its own palette color (one of the top extensions).
    var hasOwnColor: Bool { Int(slot) < ExtensionStats.paletteSlotCount }
}

/// The columns, which are also the sort keys.
enum ExtensionColumn: String, CaseIterable, Sendable {
    case color, name, kind, bytes, percent, files

    var title: String {
        switch self {
        case .color: ""
        case .name: String(localized: "Extension", bundle: .l10n, comment: "Extension list column title: the file name extension.")
        case .kind: String(localized: "Description", bundle: .l10n, comment: "Extension list column title: the kind of file.")
        case .bytes: String(localized: "Bytes", bundle: .l10n, comment: "Extension list column title: total size of the files.")
        case .percent: String(localized: "% of Total", bundle: .l10n,
                              comment: "Extension list column title: share of everything scanned, in percent.")
        case .files: String(localized: "Files", bundle: .l10n, comment: "Extension list column title: number of files.")
        }
    }

    /// The first click on a header sorts numbers largest first and text A to Z.
    var defaultAscending: Bool {
        switch self {
        case .name, .kind, .color: true
        case .bytes, .percent, .files: false
        }
    }
}

struct ExtensionSort: Equatable, Sendable {
    var column: ExtensionColumn
    var ascending: Bool

    /// Bytes, largest first.
    static let `default` = ExtensionSort(column: .bytes, ascending: false)

    static let defaultsKey = "MDSExtensionSort"

    /// "bytes.desc", "name.asc", ... (persisted across launches).
    var encoded: String { column.rawValue + (ascending ? ".asc" : ".desc") }

    init(column: ExtensionColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    init?(encoded raw: String) {
        let parts = raw.split(separator: ".")
        guard parts.count == 2, let col = ExtensionColumn(rawValue: String(parts[0])), col != .color,
              parts[1] == "asc" || parts[1] == "desc" else { return nil }
        self.init(column: col, ascending: parts[1] == "asc")
    }
}

/// The list's content: rows plus whole-scan totals (never re-scoped to the treemap zoom, P1-15).
struct ExtensionListSnapshot: Equatable, Sendable {
    var rows: [ExtensionRow]
    var totalBytes: UInt64
    var totalFiles: UInt64

    static let empty = ExtensionListSnapshot(rows: [], totalBytes: 0, totalFiles: 0)

    /// Built from the final `ExtensionStats` (P1-06), with colors from the treemap palette
    /// (indexed by extension ID; a missing entry falls back to the "other" gray, P1-55).
    /// Rows come out by bytes descending, ties by extension ID.
    static func build(stats: ExtensionStats, names: [String], colors: [SIMD3<Float>]) -> ExtensionListSnapshot {
        let other = ExtensionSwatchColor.other
        var rows: [ExtensionRow] = []
        let ranked = stats.ranked
        rows.reserveCapacity(ranked.count)
        for e in ranked {
            let i = Int(e)
            rows.append(ExtensionRow(
                ext: e,
                name: i < names.count ? names[i] : "",
                bytes: stats.bytes[i],
                files: stats.files[i],
                slot: i < stats.paletteSlot.count ? stats.paletteSlot[i] : UInt8(ExtensionStats.paletteSlotCount),
                color: i < colors.count ? colors[i] : other))
        }
        return ExtensionListSnapshot(rows: rows, totalBytes: stats.totalBytes, totalFiles: stats.totalFiles)
    }

    /// The snapshot of a finalized tree, or nil before finalize.
    static func build(tree: FileTree) -> ExtensionListSnapshot? {
        guard let stats = tree.extensionStats else { return nil }
        return build(stats: stats, names: tree.extensionTable.names, colors: ExtensionSwatchColor.palette(for: tree))
    }

    /// Share of the whole scan, 0...1.
    func fraction(_ row: ExtensionRow) -> Double {
        totalBytes == 0 ? 0 : Double(row.bytes) / Double(totalBytes)
    }
}

// MARK: Sorting

enum ExtensionSorting {
    /// Sorts rows by `sort`. Ties fall back to bytes descending, then name, then ID, so the
    /// order is stable across refreshes. `kind` supplies the Description text.
    static func sorted(_ rows: [ExtensionRow], by sort: ExtensionSort, kind: (ExtensionRow) -> String) -> [ExtensionRow] {
        func tieBreak(_ a: ExtensionRow, _ b: ExtensionRow) -> Bool {
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            if a.name != b.name { return a.name < b.name }
            return a.ext < b.ext
        }
        // Precompute text keys once (Description lookups are not free).
        switch sort.column {
        case .name, .kind:
            let keys: [String] = rows.map { sort.column == .name ? $0.name : kind($0) }
            var idx = Array(rows.indices)
            idx.sort { i, j in
                let a = rows[i], b = rows[j]
                // "(no extension)" and empty descriptions sort last either way.
                let ka = keys[i], kb = keys[j]
                if ka.isEmpty != kb.isEmpty { return kb.isEmpty }
                let c = ka.localizedStandardCompare(kb)
                if c != .orderedSame { return sort.ascending ? c == .orderedAscending : c == .orderedDescending }
                return tieBreak(a, b)
            }
            return idx.map { rows[$0] }
        case .color:
            return rows.sorted { a, b in
                if a.slot != b.slot { return sort.ascending ? a.slot < b.slot : a.slot > b.slot }
                return tieBreak(a, b)
            }
        case .bytes, .percent:
            return rows.sorted { a, b in
                if a.bytes != b.bytes { return sort.ascending ? a.bytes < b.bytes : a.bytes > b.bytes }
                return tieBreak(a, b)
            }
        case .files:
            return rows.sorted { a, b in
                if a.files != b.files { return sort.ascending ? a.files < b.files : a.files > b.files }
                return tieBreak(a, b)
            }
        }
    }
}

// MARK: Text

enum ExtensionText {
    /// "% of Total" and "% of Parent" text: one decimal ("12.3%"), "<0.1%" for a non-zero share
    /// that would round to zero, "100%" and "0%" exact. Uses the locale's decimal separator and
    /// the localized percent pattern (the sign's place and spacing differ by language).
    static func percent(_ fraction: Double, decimalSeparator: String = ".") -> String {
        if fraction <= 0 { return percentSign("0") }
        if fraction >= 1 { return percentSign("100") }
        let tenths = (fraction * 1000).rounded()
        if tenths < 1 {
            let smallest = percentSign("0" + decimalSeparator + "1")
            return String(localized: "<\(smallest)", bundle: .l10n,
                          comment: "A share too small to show, as in “<0.1%”. %@ is the smallest percentage shown.")
        }
        if tenths >= 1000 { return percentSign("100") }
        let t = Int(tenths)
        return percentSign("\(t / 10)\(decimalSeparator)\(t % 10)")
    }

    /// A formatted number with the percent sign: "42.1%".
    static func percentSign(_ number: String) -> String {
        String(localized: "\(number)%", bundle: .l10n,
               comment: "A percentage in the tree and the extension list. %@ is the number, already formatted, such as 42.1.")
    }

    /// The Description column: the system's name for the type (`UTType`), first letter
    /// capitalized ("JPEG image", "Property list"). Extensions the system does not know show
    /// "XYZ file"; no extension shows nothing.
    static func kind(forExtension name: String) -> String {
        guard !name.isEmpty else { return "" }
        if let t = UTType(filenameExtension: name), !t.isDynamic, let d = t.localizedDescription, !d.isEmpty {
            return d.prefix(1).uppercased() + d.dropFirst()
        }
        return String(localized: "\(name.uppercased()) file", bundle: .l10n,
                      comment: "Description column for an extension macOS does not know. %@ is the extension in capitals, such as XYZ.")
    }
}

/// Description cache, per extension ID. Lookups are about 4 µs each, so they are made
/// lazily for the rows on screen, and all at once only when sorting by Description.
@MainActor
final class ExtensionKindCache {
    private var cache: [UInt16: String] = [:]

    func kind(_ row: ExtensionRow) -> String {
        if let k = cache[row.ext] { return k }
        let k = ExtensionText.kind(forExtension: row.name)
        cache[row.ext] = k
        return k
    }

    func removeAll() { cache.removeAll() }
}

// MARK: Highlight after a mutation

@MainActor
enum ExtensionHighlight {
    /// After a detach or reattach (P1-55): if the highlighted extension has no visible file
    /// left, its row is gone and the highlight clears. Returns true when it cleared it.
    /// Undo brings the row back but never the highlight (nothing here re-sets it).
    @discardableResult
    static func reconcile(_ selection: SelectionModel, tree: FileTree?) -> Bool {
        guard let h = selection.highlightedExtension, let tree, let stats = tree.extensionStats else { return false }
        let i = Int(h)
        if i < stats.files.count, stats.files[i] > 0 { return false }
        selection.setHighlight(nil, origin: .extensionList)
        return true
    }
}
