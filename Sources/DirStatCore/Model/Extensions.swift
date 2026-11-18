import Synchronization

/// The extension rule (P1-53): the text after the last dot, lowercased, if it is 1 to 16
/// characters, contains at least one letter and has no whitespace. A name that starts with a
/// dot and has no other dot has none. `archive.tar.gz` is `gz`.
public enum ExtensionRule {
    public static let maxLength = 16

    public static func extensionOf(_ name: String) -> String? {
        var bytes = Array(name.utf8)
        return bytes.withUnsafeMutableBufferPointer { extensionOf(nameBytes: UnsafeRawBufferPointer($0)) }
    }

    /// Extension of a raw UTF-8 file name, or nil for "(no extension)".
    public static func extensionOf(nameBytes name: UnsafeRawBufferPointer) -> String? {
        let n = name.count
        guard n > 1 else { return nil }
        var dot = n - 1
        while dot >= 0 && name[dot] != 0x2E { dot -= 1 }
        // No dot, a leading dot only (".bashrc"), or a trailing dot ("file.").
        guard dot > 0, dot < n - 1 else { return nil }
        let start = dot + 1
        let len = n - start
        var ascii = true
        for i in start ..< n where name[i] >= 0x80 { ascii = false; break }
        if ascii {
            guard len <= maxLength else { return nil }
            var hasLetter = false
            var buf: (UInt64, UInt64) = (0, 0)
            return withUnsafeMutableBytes(of: &buf) { out -> String? in
                for k in 0 ..< len {
                    var b = name[start + k]
                    switch b {
                    case 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: return nil
                    case 0x41 ... 0x5A: b += 0x20; hasLetter = true
                    case 0x61 ... 0x7A: hasLetter = true
                    default: break
                    }
                    out[k] = b
                }
                guard hasLetter else { return nil }
                return String(decoding: UnsafeRawBufferPointer(rebasing: out[0 ..< len]), as: UTF8.self)
            }
        }
        let s = String(decoding: UnsafeRawBufferPointer(rebasing: name[start ..< n]), as: UTF8.self)
        guard s.count >= 1, s.count <= maxLength else { return nil }
        guard s.contains(where: { $0.isLetter }), !s.contains(where: { $0.isWhitespace }) else { return nil }
        return s.lowercased()
    }
}

/// Extension names interned to 16-bit IDs, shared by the scanner workers and the store.
/// ID 0 is "(no extension)". Thread-safe; IDs never change once assigned.
public final class ExtensionTable: Sendable {
    public static let none: UInt16 = 0
    /// Display name of ID 0.
    public static let noExtensionName = "(no extension)"

    private struct State {
        var names: [String]
        var ids: [String: UInt16]
        var overflowed = 0
    }

    private let state: Mutex<State>

    public init() {
        state = Mutex(State(names: [""], ids: [:]))
    }

    /// Pre-seeded table: `names[i]` gets ID `i`. `names[0]` must be the empty extension.
    public init(names: [String]) {
        var ids: [String: UInt16] = [:]
        for (i, n) in names.enumerated() where i > 0 { ids[n] = UInt16(i) }
        let seeded = names.isEmpty ? [""] : names
        state = Mutex(State(names: seeded, ids: ids))
    }

    /// The ID for `ext`, assigning a new one if needed. When all 65,535 IDs are used, further
    /// new extensions map to ID 0 and are counted in `overflowCount`.
    public func intern(_ ext: String) -> UInt16 {
        state.withLock { s in
            if let id = s.ids[ext] { return id }
            guard s.names.count <= Int(UInt16.max) else { s.overflowed += 1; return ExtensionTable.none }
            let id = UInt16(s.names.count)
            s.names.append(ext)
            s.ids[ext] = id
            return id
        }
    }

    public func id(of ext: String) -> UInt16? {
        state.withLock { $0.ids[ext] }
    }

    public func name(_ id: UInt16) -> String {
        state.withLock { Int(id) < $0.names.count ? $0.names[Int(id)] : "" }
    }

    /// Snapshot of all names, indexed by ID ("" for ID 0).
    public var names: [String] { state.withLock { $0.names } }
    public var count: Int { state.withLock { $0.names.count } }
    public var overflowCount: Int { state.withLock { $0.overflowed } }
}

/// Per-extension bytes and file counts (regular files only), plus the frozen palette.
///
/// Built at finalize. Detach and reattach adjust `bytes` and `files`; the palette slots are
/// assigned once at finalize and never change for the life of the loaded tree (P1-55).
/// Bytes are counted sizes: a hard link that is not its group's owner adds its file to `files`
/// but zero to `bytes`.
public struct ExtensionStats: Sendable {
    /// Number of distinct palette colors. Ranks `0 ..< paletteSlotCount` get their own slot;
    /// every other extension shares slot `paletteSlotCount` ("other").
    public static let paletteSlotCount = 12

    /// Indexed by extension ID.
    public internal(set) var bytes: [UInt64]
    public internal(set) var files: [UInt64]
    /// Palette slot per extension ID, frozen at finalize.
    public let paletteSlot: [UInt8]

    public var totalBytes: UInt64 { bytes.reduce(0, &+) }
    public var totalFiles: UInt64 { files.reduce(0, &+) }

    /// Extension IDs that have at least one visible file, by bytes descending (ties: ascending ID).
    public var ranked: [UInt16] {
        let ids = files.indices.filter { files[$0] > 0 }
        return ids.sorted { bytes[$0] > bytes[$1] || (bytes[$0] == bytes[$1] && $0 < $1) }.map { UInt16($0) }
    }

    init(bytes: [UInt64], files: [UInt64]) {
        self.bytes = bytes
        self.files = files
        var slots = [UInt8](repeating: UInt8(ExtensionStats.paletteSlotCount), count: bytes.count)
        let ranked = bytes.indices.filter { files[$0] > 0 }
            .sorted { bytes[$0] > bytes[$1] || (bytes[$0] == bytes[$1] && $0 < $1) }
        for (rank, e) in ranked.prefix(ExtensionStats.paletteSlotCount).enumerated() { slots[e] = UInt8(rank) }
        paletteSlot = slots
    }

    /// Counts every visible regular file of `tree`, in parallel.
    init(tree: FileTree) {
        let extCount = max(tree.extensionTable.count, 1)
        let n = tree.count
        let visible = tree.visibilityMask()
        // Few chunks: each holds a full per-extension array (home folders have 20k+ extensions).
        let chunks = max(1, min(8, n / 65_536))
        let chunk = (n + chunks - 1) / chunks
        let partB = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: max(chunks, 1) * extCount)
        let partF = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: max(chunks, 1) * extCount)
        partB.initialize(repeating: 0)
        partF.initialize(repeating: 0)
        defer { partB.deallocate(); partF.deallocate() }
        let flags = tree.cFlags.base, ext = tree.cExt.base, size = tree.cSize.base
        let fileMask = NodeFlags.directory.rawValue | NodeFlags.symlink.rawValue | NodeFlags.special.rawValue
        let vis = UncheckedSendable(value: visible)
        parallelFor(chunks) { c in
            let lo = c * chunk, hi = min(lo + chunk, n)
            let b = partB.baseAddress! + c * extCount, f = partF.baseAddress! + c * extCount
            for i in lo ..< hi where flags[i] & fileMask == 0 {
                if let v = vis.value, v[i] == 0 { continue }
                let e = Int(ext[i])
                b[e] &+= size[i]
                f[e] &+= 1
            }
        }
        var bytes = [UInt64](repeating: 0, count: extCount)
        var files = [UInt64](repeating: 0, count: extCount)
        for c in 0 ..< chunks {
            for e in 0 ..< extCount {
                bytes[e] &+= partB[c * extCount + e]
                files[e] &+= partF[c * extCount + e]
            }
        }
        self.init(bytes: bytes, files: files)
    }

    mutating func add(ext: UInt16, bytes b: UInt64, files f: UInt64) {
        bytes[Int(ext)] &+= b
        files[Int(ext)] &+= f
    }

    mutating func subtract(ext: UInt16, bytes b: UInt64, files f: UInt64) {
        bytes[Int(ext)] &-= b
        files[Int(ext)] &-= f
    }
}
