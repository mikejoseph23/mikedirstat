/// Node identifier. Assigned when the node is appended and never changed afterwards (P1-01).
public typealias NodeID = UInt32

/// Compact, array-backed tree store (spike prototype, Milestone 3).
///
/// - One struct-of-arrays slot per node, no per-node objects.
/// - Names live in one shared UTF-8 arena.
/// - A directory's direct children are appended as one contiguous block, in arrival order
///   (not sorted). `firstChild ..< firstChild + childCount` is the block. Size-descending
///   order comes from `SizeOrder`, never from physical order (P2-01).
/// - A child's ID is always greater than its parent's, so totals roll up in one reverse pass.
public struct FileTree: Sendable {
    public static let directoryFlag: UInt8 = 1
    public static let noParent: NodeID = .max

    /// Parent ID (`noParent` for the root).
    public private(set) var parent: [UInt32] = []
    /// First child's ID (directories with children only; 0 otherwise).
    public private(set) var firstChild: [UInt32] = []
    /// Number of direct children.
    public private(set) var childCount: [UInt32] = []
    /// Allocated bytes. Files: own size. Directories: subtree total after `rollUp()`.
    public private(set) var size: [UInt64] = []
    /// Offset of the name in `nameArena`.
    public private(set) var nameOffset: [UInt32] = []
    /// Name length in bytes (APFS names are at most 255 UTF-8 bytes).
    public private(set) var nameLength: [UInt8] = []
    /// Extension ID (index into `extensions`; 0 means no extension). Directories: 0.
    public private(set) var ext: [UInt16] = []
    /// Bit flags (`directoryFlag`, later: package, hard-link owner, dataless, error).
    public private(set) var flags: [UInt8] = []
    /// Modification time, seconds since 1970.
    public private(set) var mtime: [UInt32] = []
    /// Directories: number of descendants after `rollUp()`. Files: 0.
    public private(set) var itemCount: [UInt32] = []
    /// Shared UTF-8 name storage.
    public private(set) var nameArena: [UInt8] = []

    /// Extension names; index 0 is the empty extension.
    public var extensions: [String]

    private var openBlockParent: NodeID = FileTree.noParent

    public var count: Int { parent.count }

    public init(rootName: String, extensions: [String], reserveNodes: Int = 0, reserveNameBytes: Int = 0) {
        self.extensions = extensions
        if reserveNodes > 0 {
            parent.reserveCapacity(reserveNodes)
            firstChild.reserveCapacity(reserveNodes)
            childCount.reserveCapacity(reserveNodes)
            size.reserveCapacity(reserveNodes)
            nameOffset.reserveCapacity(reserveNodes)
            nameLength.reserveCapacity(reserveNodes)
            ext.reserveCapacity(reserveNodes)
            flags.reserveCapacity(reserveNodes)
            mtime.reserveCapacity(reserveNodes)
            itemCount.reserveCapacity(reserveNodes)
        }
        if reserveNameBytes > 0 { nameArena.reserveCapacity(reserveNameBytes) }
        appendRaw(parent: FileTree.noParent, name: Array(rootName.utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)
    }

    @inline(__always) public func isDirectory(_ id: NodeID) -> Bool {
        flags[Int(id)] & FileTree.directoryFlag != 0
    }

    public func name(_ id: NodeID) -> String {
        let off = Int(nameOffset[Int(id)])
        let len = Int(nameLength[Int(id)])
        return String(decoding: nameArena[off ..< off + len], as: UTF8.self)
    }

    public func children(_ id: NodeID) -> Range<Int> {
        let first = Int(firstChild[Int(id)])
        return first ..< first + Int(childCount[Int(id)])
    }

    /// Path of IDs from `ancestor` down to `id` inclusive, or nil if `ancestor` is not an ancestor.
    public func path(from ancestor: NodeID, to id: NodeID) -> [NodeID]? {
        var chain: [NodeID] = [id]
        var cur = id
        while cur != ancestor {
            let p = parent[Int(cur)]
            if p == FileTree.noParent { return nil }
            chain.append(p)
            cur = p
        }
        return chain.reversed()
    }

    // MARK: Appending

    /// Starts the contiguous child block of `dir`. Only `appendChild` may follow until `endChildren`.
    public mutating func beginChildren(of dir: NodeID) {
        precondition(openBlockParent == FileTree.noParent, "a child block is already open")
        precondition(isDirectory(dir) && childCount[Int(dir)] == 0, "directory already listed")
        openBlockParent = dir
        firstChild[Int(dir)] = UInt32(count)
    }

    @discardableResult
    public mutating func appendChild<Name: Collection>(
        name: Name, isDirectory: Bool, size: UInt64, ext: UInt16, mtime: UInt32
    ) -> NodeID where Name.Element == UInt8 {
        precondition(openBlockParent != FileTree.noParent, "no open child block")
        return appendRaw(parent: openBlockParent, name: name, isDirectory: isDirectory, size: size, ext: ext, mtime: mtime)
    }

    public mutating func endChildren() {
        let dir = Int(openBlockParent)
        childCount[dir] = UInt32(count) - firstChild[dir]
        if childCount[dir] == 0 { firstChild[dir] = 0 }
        openBlockParent = FileTree.noParent
    }

    @discardableResult
    private mutating func appendRaw<Name: Collection>(
        parent p: NodeID, name: Name, isDirectory: Bool, size s: UInt64, ext e: UInt16, mtime m: UInt32
    ) -> NodeID where Name.Element == UInt8 {
        let id = NodeID(count)
        precondition(count < Int(UInt32.max - 1), "node count overflow")
        parent.append(p)
        firstChild.append(0)
        childCount.append(0)
        size.append(isDirectory ? 0 : s)
        nameOffset.append(UInt32(nameArena.count))
        let len = min(name.count, 255)
        nameLength.append(UInt8(len))
        nameArena.append(contentsOf: name.prefix(len))
        ext.append(isDirectory ? 0 : e)
        flags.append(isDirectory ? FileTree.directoryFlag : 0)
        mtime.append(m)
        itemCount.append(0)
        return id
    }

    /// Recomputes directory sizes and item counts bottom-up. Valid because child ID > parent ID.
    public mutating func rollUp() {
        let n = count
        size.withUnsafeMutableBufferPointer { sz in
            itemCount.withUnsafeMutableBufferPointer { ic in
                flags.withUnsafeBufferPointer { fl in
                    parent.withUnsafeBufferPointer { par in
                        for i in 0 ..< n where fl[i] & FileTree.directoryFlag != 0 {
                            sz[i] = 0
                            ic[i] = 0
                        }
                        var i = n - 1
                        while i > 0 {
                            let p = Int(par[i])
                            sz[p] &+= sz[i]
                            ic[p] &+= ic[i] &+ 1
                            i -= 1
                        }
                    }
                }
            }
        }
    }

    // MARK: Memory accounting

    /// Bytes used by each column (count times element size), for the bytes-per-node report.
    /// Capacity is not used: the allocator may hand back a larger recycled block.
    public func memoryBreakdown() -> [(name: String, bytes: Int)] {
        [
            ("parent", parent.count * 4),
            ("firstChild", firstChild.count * 4),
            ("childCount", childCount.count * 4),
            ("size", size.count * 8),
            ("nameOffset", nameOffset.count * 4),
            ("nameLength", nameLength.count),
            ("ext", ext.count * 2),
            ("flags", flags.count),
            ("mtime", mtime.count * 4),
            ("itemCount", itemCount.count * 4),
            ("nameArena", nameArena.count),
        ]
    }
}
