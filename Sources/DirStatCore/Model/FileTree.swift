import Darwin

/// Compact, array-backed tree store (architecture decisions, "`FileTree` layout").
///
/// - Struct of arrays, one slot per node, no per-node objects. Every column lives in a large
///   virtual reservation (`MappedColumn`), so appending never reallocates or copies (P1-01).
/// - A node's ID is assigned when it is appended and never changes. Each directory's direct
///   children are appended as one contiguous block when its listing is merged:
///   `firstChild ..< firstChild + childCount`. There is no renumber pass. Size-descending order
///   comes from `sizeOrder`, never from physical order (P2-01).
/// - A child's ID is always greater than its parent's.
/// - `size` holds the **counted** allocated bytes: a file's own allocated size (zero for a hard
///   link that is not its group's owner), a directory's live roll-up of its visible subtree.
///   `allocatedSize(_:)` gives the size to display.
/// - Names live in one shared UTF-8 arena (at most 255 bytes each).
///
/// Ownership: during a scan the main actor owns the store and is the only writer
/// (`ScanSession` merges on it). After finalize the store is read-only except through
/// `mutationGate`, which cancels and waits out readers before mutating (P2-02). The class is
/// `@unchecked Sendable` so off-main readers (treemap layout) can hold it under those rules.
public final class FileTree: @unchecked Sendable {
    public static let directoryFlag: UInt16 = NodeFlags.directory.rawValue
    public static let noParent: NodeID = .max
    /// Default node capacity: 268M nodes of reserved address space (about 16 GB virtual,
    /// committed only as used).
    public static let defaultCapacity = 1 << 28

    public let capacity: Int
    /// Nodes appended so far, tombstones included.
    public private(set) var count = 0
    /// The resolved path of the root node (no trailing slash except for "/").
    public let rootPath: String
    public let extensionTable: ExtensionTable
    /// Bumped by every change to sizes or structure (merge, finalize, detach, reattach).
    /// Sorted child views remember the revision they were built at.
    public internal(set) var revision: UInt64 = 0
    public internal(set) var isFinalized = false
    /// Available after finalize.
    public internal(set) var sizeOrder: SizeOrder?
    /// Available after finalize.
    public internal(set) var extensionStats: ExtensionStats?
    public internal(set) var hardLinks = HardLinkTable()
    /// The only way to mutate the store after finalize.
    public let mutationGate = MutationGate()
    /// Number of tombstoned nodes (vanished during the scan, or detached).
    public internal(set) var tombstoneCount = 0

    // Columns.
    let cParent: MappedColumn<UInt32>
    let cFirstChild: MappedColumn<UInt32>
    let cChildCount: MappedColumn<UInt32>
    let cSize: MappedColumn<UInt64>
    let cLogical: MappedColumn<UInt64>
    let cNameOffset: MappedColumn<UInt32>
    let cNameLength: MappedColumn<UInt8>
    let cExt: MappedColumn<UInt16>
    let cFlags: MappedColumn<UInt16>
    let cMtime: MappedColumn<UInt32>
    let cItemCount: MappedColumn<UInt32>
    let cArena: MappedColumn<UInt8>
    var arenaCount = 0

    // Side tables.
    /// Directory-only side table: pending-descendant counters of listed, not yet complete
    /// directories (P1-03). An entry is removed when its directory completes, so the table
    /// holds only the scan frontier's ancestors.
    var pendingCounts: [NodeID: UInt32] = [:]
    /// errno per inaccessible folder.
    var inaccessibleErrno: [NodeID: Int32] = [:]
    /// Lazily sorted child views (see `SortedChildren.swift`).
    var sortCache: [SortCacheKey: SortCacheEntry] = [:]

    private var openBlockParent: NodeID = FileTree.noParent

    // MARK: Init

    /// An empty store holding only the root directory (pending, not listed).
    public init(rootPath: String, rootName: String? = nil, extensionTable: ExtensionTable = ExtensionTable(),
                capacity: Int = FileTree.defaultCapacity) {
        precondition(capacity >= 1 && capacity < Int(UInt32.max - 1))
        self.capacity = capacity
        self.rootPath = rootPath
        self.extensionTable = extensionTable
        cParent = MappedColumn(capacity: capacity)
        cFirstChild = MappedColumn(capacity: capacity)
        cChildCount = MappedColumn(capacity: capacity)
        cSize = MappedColumn(capacity: capacity)
        cLogical = MappedColumn(capacity: capacity)
        cNameOffset = MappedColumn(capacity: capacity)
        cNameLength = MappedColumn(capacity: capacity)
        cExt = MappedColumn(capacity: capacity)
        cFlags = MappedColumn(capacity: capacity)
        cMtime = MappedColumn(capacity: capacity)
        cItemCount = MappedColumn(capacity: capacity)
        // Name offsets are 32-bit: the arena is capped at 4 GiB.
        cArena = MappedColumn(capacity: min(capacity * 64, Int(UInt32.max)))
        let name = rootName ?? FileTree.lastComponent(of: rootPath)
        _ = appendNode(parent: FileTree.noParent, name: Array(name.utf8), flags: .directory,
                       size: 0, logical: 0, ext: 0, mtime: 0)
    }

    /// Builder for synthetic trees (spike and benchmark compatible): `extensions[i]` gets ID `i`.
    public convenience init(rootName: String, extensions: [String], reserveNodes: Int = 0, reserveNameBytes: Int = 0) {
        let cap = reserveNodes > 0 ? max(reserveNodes + 1, 1024) : FileTree.defaultCapacity
        self.init(rootPath: rootName, rootName: rootName, extensionTable: ExtensionTable(names: extensions), capacity: cap)
    }

    deinit {
        for c in [cParent.release, cFirstChild.release, cChildCount.release, cSize.release, cLogical.release,
                  cNameOffset.release, cNameLength.release, cExt.release, cFlags.release, cMtime.release,
                  cItemCount.release, cArena.release] { c() }
    }

    static func lastComponent(of path: String) -> String {
        if path == "/" { return "/" }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let last = trimmed.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? trimmed
        var bytes = Array(last.utf8)
        if bytes.count > 255 { bytes = Array(bytes.prefix(255)) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Column views

    public var parent: ColumnView<UInt32> { ColumnView(cParent.base, count) }
    public var firstChild: ColumnView<UInt32> { ColumnView(cFirstChild.base, count) }
    /// Direct children in the block, tombstones included. Use `visibleChildCount(_:)` for display.
    public var childCount: ColumnView<UInt32> { ColumnView(cChildCount.base, count) }
    /// Counted allocated bytes (see the type documentation).
    public var size: ColumnView<UInt64> { ColumnView(cSize.base, count) }
    /// Files: own logical size. Directories: roll-up of counted files' logical sizes.
    public var logicalSize: ColumnView<UInt64> { ColumnView(cLogical.base, count) }
    public var nameOffset: ColumnView<UInt32> { ColumnView(cNameOffset.base, count) }
    public var nameLength: ColumnView<UInt8> { ColumnView(cNameLength.base, count) }
    /// Extension ID (regular files; 0 for everything else).
    public var ext: ColumnView<UInt16> { ColumnView(cExt.base, count) }
    /// `NodeFlags` raw values.
    public var flags: ColumnView<UInt16> { ColumnView(cFlags.base, count) }
    /// Modification time, seconds since 1970 (clamped to UInt32).
    public var mtime: ColumnView<UInt32> { ColumnView(cMtime.base, count) }
    /// Directories: number of visible descendants (files and folders). Files: 0.
    public var itemCount: ColumnView<UInt32> { ColumnView(cItemCount.base, count) }
    public var nameArena: ColumnView<UInt8> { ColumnView(cArena.base, arenaCount) }

    /// Extension names by ID (snapshot of the shared table).
    public var extensions: [String] { extensionTable.names }

    // MARK: Node accessors

    @inline(__always) public func nodeFlags(_ id: NodeID) -> NodeFlags {
        NodeFlags(rawValue: cFlags.base[Int(id)])
    }

    @inline(__always) public func isDirectory(_ id: NodeID) -> Bool {
        cFlags.base[Int(id)] & FileTree.directoryFlag != 0
    }

    @inline(__always) public func isTombstoned(_ id: NodeID) -> Bool {
        cFlags.base[Int(id)] & NodeFlags.tombstone.rawValue != 0
    }

    /// False when the node or any ancestor is tombstoned (P2-04).
    public func isVisible(_ id: NodeID) -> Bool {
        var cur = id
        while true {
            if isTombstoned(cur) { return false }
            let p = cParent.base[Int(cur)]
            if p == FileTree.noParent { return true }
            cur = p
        }
    }

    public func name(_ id: NodeID) -> String {
        String(decoding: nameBytes(id), as: UTF8.self)
    }

    public func nameBytes(_ id: NodeID) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: cArena.base + Int(cNameOffset.base[Int(id)]), count: Int(cNameLength.base[Int(id)]))
    }

    /// The child block of `id`, tombstones included.
    public func children(_ id: NodeID) -> Range<Int> {
        let first = Int(cFirstChild.base[Int(id)])
        return first ..< first + Int(cChildCount.base[Int(id)])
    }

    /// Direct children that are not tombstoned, in physical (arrival) order.
    public func visibleChildren(_ id: NodeID) -> [NodeID] {
        children(id).compactMap { isTombstoned(NodeID($0)) ? nil : NodeID($0) }
    }

    public func visibleChildCount(_ id: NodeID) -> Int {
        if tombstoneCount == 0 { return Int(cChildCount.base[Int(id)]) }
        var n = 0
        for c in children(id) where !isTombstoned(NodeID(c)) { n += 1 }
        return n
    }

    public func directoryState(_ id: NodeID) -> DirectoryState? {
        let f = nodeFlags(id)
        guard f.contains(.directory) else { return nil }
        if f.contains(.complete) { return .complete }
        return f.contains(.listed) ? .listed : .pending
    }

    /// Pending-descendant counter: folders below `id` not listed yet (0 once complete).
    public func pendingDescendants(_ id: NodeID) -> Int {
        Int(pendingCounts[id] ?? 0)
    }

    public func inaccessibleCause(_ id: NodeID) -> InaccessibleCause? {
        guard nodeFlags(id).contains(.inaccessible) else { return nil }
        return InaccessibleCause(errno: inaccessibleErrno[id] ?? EIO)
    }

    /// Allocated size to display: the counted size, except a hard link that is not its group's
    /// owner shows the group's full size ("hard link, counted at ...").
    public func allocatedSize(_ id: NodeID) -> UInt64 {
        let f = cFlags.base[Int(id)]
        if f & NodeFlags.hardLink.rawValue != 0 && f & NodeFlags.hardLinkOwner.rawValue == 0,
           let g = hardLinks.group(of: id) {
            return hardLinks.groups[g].allocated
        }
        return cSize.base[Int(id)]
    }

    /// Logical bytes a file adds to its ancestors (zero for a non-owner hard link).
    @inline(__always) func countedLogical(_ i: Int) -> UInt64 {
        let f = cFlags.base[i]
        if f & NodeFlags.hardLink.rawValue != 0 && f & NodeFlags.hardLinkOwner.rawValue == 0 { return 0 }
        return cLogical.base[i]
    }

    public func hardLinkInfo(_ id: NodeID) -> HardLinkInfo? {
        guard let g = hardLinks.group(of: id) else { return nil }
        let group = hardLinks.groups[g]
        return HardLinkInfo(groupIndex: g, owner: group.owner, isOwner: group.owner == id, allocated: group.allocated,
                            linkCount: group.linkCount, seenLinks: group.links.count,
                            visibleLinks: group.links.reduce(0) { $0 + (isVisible($1) ? 1 : 0) })
    }

    // MARK: Paths

    /// IDs from `ancestor` down to `id` inclusive, or nil if `ancestor` is not an ancestor.
    public func path(from ancestor: NodeID, to id: NodeID) -> [NodeID]? {
        var chain: [NodeID] = [id]
        var cur = id
        while cur != ancestor {
            let p = cParent.base[Int(cur)]
            if p == FileTree.noParent { return nil }
            chain.append(p)
            cur = p
        }
        return chain.reversed()
    }

    /// Full path bytes of a node: `rootPath` plus the names below the root.
    public func pathBytes(of id: NodeID) -> [UInt8] {
        var chain: [NodeID] = []
        var cur = id
        while cur != 0 {
            chain.append(cur)
            cur = cParent.base[Int(cur)]
        }
        var out = Array(rootPath.utf8)
        let rootEndsWithSlash = out.last == 0x2F
        for (k, n) in chain.reversed().enumerated() {
            if !(k == 0 && rootEndsWithSlash) { out.append(0x2F) }
            out.append(contentsOf: nameBytes(n))
        }
        return out
    }

    /// Full POSIX path of a node.
    public func path(of id: NodeID) -> String {
        String(decoding: pathBytes(of: id), as: UTF8.self)
    }

    /// The visible node at `path`, or nil. `path` must be at or below `rootPath`; components
    /// are matched byte for byte (no normalization).
    public func node(atPath path: String) -> NodeID? {
        var p = path
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p == rootPath { return isTombstoned(0) ? nil : 0 }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard p.hasPrefix(prefix) else { return nil }
        let rest = p.utf8.dropFirst(prefix.utf8.count)
        var cur: NodeID = 0
        for comp in rest.split(separator: 0x2F, omittingEmptySubsequences: true) {
            guard let next = child(of: cur, named: comp) else { return nil }
            cur = next
        }
        return cur
    }

    /// The visible direct child of `dir` whose name is exactly `name`.
    public func child<C: Collection>(of dir: NodeID, named name: C) -> NodeID? where C.Element == UInt8 {
        guard isDirectory(dir), !isTombstoned(dir) else { return nil }
        let target = Array(name)
        for c in children(dir) {
            let id = NodeID(c)
            if isTombstoned(id) { continue }
            let nb = nameBytes(id)
            if nb.count == target.count && nb.elementsEqual(target) { return id }
        }
        return nil
    }

    // MARK: Appending

    /// Appends one node. The caller keeps the child-block invariant.
    @inline(__always)
    func appendNode<Name: Collection>(parent p: NodeID, name: Name, flags: NodeFlags, size s: UInt64, logical l: UInt64,
                                      ext e: UInt16, mtime m: UInt32) -> NodeID where Name.Element == UInt8 {
        let i = count
        precondition(i < capacity, "FileTree capacity (\(capacity) nodes) exceeded")
        let len = min(name.count, 255)
        precondition(arenaCount + len <= cArena.capacity, "FileTree name arena exceeded")
        cParent.base[i] = p
        cFirstChild.base[i] = 0
        cChildCount.base[i] = 0
        cSize.base[i] = s
        cLogical.base[i] = l
        cNameOffset.base[i] = UInt32(arenaCount)
        cNameLength.base[i] = UInt8(len)
        var k = arenaCount
        for b in name.prefix(len) { cArena.base[k] = b; k += 1 }
        arenaCount = k
        cExt.base[i] = e
        cFlags.base[i] = flags.rawValue
        cMtime.base[i] = m
        cItemCount.base[i] = 0
        count = i + 1
        return NodeID(i)
    }

    @inline(__always)
    func appendNode(parent p: NodeID, nameBytes: UnsafeRawBufferPointer, flags: UInt16, size s: UInt64, logical l: UInt64,
                    ext e: UInt16, mtime m: UInt32) -> NodeID {
        let i = count
        precondition(i < capacity, "FileTree capacity (\(capacity) nodes) exceeded")
        let len = min(nameBytes.count, 255)
        precondition(arenaCount + len <= cArena.capacity, "FileTree name arena exceeded")
        cParent.base[i] = p
        cFirstChild.base[i] = 0
        cChildCount.base[i] = 0
        cSize.base[i] = s
        cLogical.base[i] = l
        cNameOffset.base[i] = UInt32(arenaCount)
        cNameLength.base[i] = UInt8(len)
        if len > 0 { memcpy(cArena.base + arenaCount, nameBytes.baseAddress!, len) }
        arenaCount += len
        cExt.base[i] = e
        cFlags.base[i] = flags
        cMtime.base[i] = m
        cItemCount.base[i] = 0
        count = i + 1
        return NodeID(i)
    }

    @inline(__always) func setFlag(_ id: NodeID, _ f: NodeFlags) { cFlags.base[Int(id)] |= f.rawValue }
    @inline(__always) func clearFlag(_ id: NodeID, _ f: NodeFlags) { cFlags.base[Int(id)] &= ~f.rawValue }

    // MARK: Builder (synthetic trees, tests)

    /// Starts the contiguous child block of `dir`. Only `appendChild` may follow until `endChildren`.
    public func beginChildren(of dir: NodeID) {
        precondition(openBlockParent == FileTree.noParent, "a child block is already open")
        precondition(isDirectory(dir) && !nodeFlags(dir).contains(.listed), "directory already listed")
        openBlockParent = dir
        cFirstChild.base[Int(dir)] = UInt32(count)
    }

    @discardableResult
    public func appendChild<Name: Collection>(
        name: Name, isDirectory: Bool, size: UInt64, ext: UInt16, mtime: UInt32,
        logical: UInt64? = nil, flags extra: NodeFlags = []
    ) -> NodeID where Name.Element == UInt8 {
        precondition(openBlockParent != FileTree.noParent, "no open child block")
        var f = extra
        if isDirectory { f.insert(.directory) }
        return appendNode(parent: openBlockParent, name: name, flags: f, size: isDirectory ? 0 : size,
                          logical: isDirectory ? 0 : (logical ?? size), ext: isDirectory ? 0 : ext, mtime: mtime)
    }

    public func endChildren() {
        let dir = Int(openBlockParent)
        cChildCount.base[dir] = UInt32(count) - cFirstChild.base[dir]
        if cChildCount.base[dir] == 0 { cFirstChild.base[dir] = 0 }
        cFlags.base[dir] |= NodeFlags.listed.rawValue
        openBlockParent = FileTree.noParent
    }

    /// Recomputes directory sizes, logical sizes, item counts and the `complete` state
    /// bottom-up over visible nodes. For builder-made trees; a scan maintains these live.
    public func rollUp() {
        let n = count
        let sz = cSize.base, lg = cLogical.base, ic = cItemCount.base, fl = cFlags.base, par = cParent.base
        let dirBit = FileTree.directoryFlag
        let visible = visibilityMask()
        var unlisted = [UInt32](repeating: 0, count: n)
        for i in 0 ..< n where fl[i] & dirBit != 0 {
            sz[i] = 0
            lg[i] = 0
            ic[i] = 0
            if fl[i] & NodeFlags.listed.rawValue == 0 { unlisted[i] = 1 }
        }
        var i = n - 1
        while i > 0 {
            defer { i -= 1 }
            if let v = visible, v[i] == 0 { continue }
            let p = Int(par[i])
            sz[p] &+= sz[i]
            lg[p] &+= fl[i] & dirBit != 0 ? lg[i] : countedLogical(i)
            ic[p] &+= ic[i] &+ 1
            unlisted[p] &+= unlisted[i]
        }
        for i in 0 ..< n where fl[i] & dirBit != 0 {
            let selfUnlisted: UInt32 = fl[i] & NodeFlags.listed.rawValue == 0 ? 1 : 0
            if unlisted[i] == selfUnlisted && selfUnlisted == 0 { fl[i] |= NodeFlags.complete.rawValue }
        }
        revision &+= 1
    }

    /// Per-node visibility (1 = visible) in one forward pass, or nil when nothing is tombstoned.
    func visibilityMask() -> [UInt8]? {
        guard tombstoneCount > 0 else { return nil }
        let n = count
        var v = [UInt8](repeating: 1, count: n)
        let fl = cFlags.base, par = cParent.base
        let tomb = NodeFlags.tombstone.rawValue
        v.withUnsafeMutableBufferPointer { v in
            for i in 0 ..< n {
                if fl[i] & tomb != 0 { v[i] = 0; continue }
                if i > 0 && v[Int(par[i])] == 0 { v[i] = 0 }
            }
        }
        return v
    }

    // MARK: Memory accounting

    /// Bytes used by each column and side table (count times element size, plus estimates for
    /// the hash tables), for the bytes-per-node report.
    public func memoryBreakdown() -> [(name: String, bytes: Int)] {
        var rows: [(String, Int)] = [
            ("parent", count * 4), ("firstChild", count * 4), ("childCount", count * 4), ("size", count * 8),
            ("logicalSize", count * 8), ("nameOffset", count * 4), ("nameLength", count), ("ext", count * 2),
            ("flags", count * 2), ("mtime", count * 4), ("itemCount", count * 4), ("nameArena", arenaCount),
        ]
        if let o = sizeOrder { rows.append(("sizeOrder", o.bytes)) }
        rows.append(("pendingCounts", pendingCounts.capacity * 12))
        rows.append(("hardLinks", hardLinks.groups.count * 72 + hardLinks.groupOfNode.capacity * 12 + hardLinks.index.capacity * 28))
        return rows
    }
}
