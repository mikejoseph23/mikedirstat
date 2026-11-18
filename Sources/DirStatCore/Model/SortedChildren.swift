/// Sort orders for child views (the tree pane's columns).
public enum ChildSortKey: Sendable, Hashable, CaseIterable {
    /// Displayed allocated size (`allocatedSize(_:)`).
    case size
    /// Finder-like: ASCII case-insensitive, digit runs compared by value, other bytes raw.
    case name
    case itemCount
    case modified
}

public struct ChildSort: Sendable, Hashable {
    public var key: ChildSortKey
    public var ascending: Bool
    public init(_ key: ChildSortKey, ascending: Bool) {
        self.key = key
        self.ascending = ascending
    }
    public static let sizeDescending = ChildSort(.size, ascending: false)

    /// True when the order depends on values that change while a scan runs.
    public var isLive: Bool { key == .size || key == .itemCount }
}

struct SortCacheKey: Hashable {
    var dir: NodeID
    var sort: ChildSort
}

struct SortCacheEntry {
    var revision: UInt64
    /// Child block size when sorted (a pending folder gains its block when listed).
    var blockCount: UInt32
    var ids: [NodeID]
}

extension FileTree {
    /// Visible children of `dir` in `sort` order, lazily sorted and cached. Ties are broken by
    /// ascending ID, so every order is total and deterministic.
    ///
    /// While a scan runs, sizes and item counts change after the view was built; the cached
    /// view is returned as is (rows do not jump on their own). Use `isSortedViewStale` to find
    /// out and `refreshSortedChildren` to re-sort (P1-04). Mutations and finalize drop the cache.
    public func sortedChildren(of dir: NodeID, by sort: ChildSort = .sizeDescending) -> [NodeID] {
        let key = SortCacheKey(dir: dir, sort: sort)
        if let hit = sortCache[key], hit.blockCount == cChildCount.base[Int(dir)] {
            return hit.ids
        }
        return refreshSortedChildren(of: dir, by: sort)
    }

    /// Re-sorts and re-caches the view.
    @discardableResult
    public func refreshSortedChildren(of dir: NodeID, by sort: ChildSort = .sizeDescending) -> [NodeID] {
        let ids = computeSortedChildren(of: dir, by: sort)
        sortCache[SortCacheKey(dir: dir, sort: sort)] = SortCacheEntry(revision: revision, blockCount: cChildCount.base[Int(dir)], ids: ids)
        return ids
    }

    /// True when a cached live-ordered view (size, item count) was built before the latest
    /// change to the store. Name and modified views are never stale. Uncached views are not stale.
    public func isSortedViewStale(of dir: NodeID, by sort: ChildSort) -> Bool {
        guard sort.isLive, let hit = sortCache[SortCacheKey(dir: dir, sort: sort)] else { return false }
        return hit.revision != revision
    }

    /// Drops every cached view (after finalize and mutations).
    public func invalidateSortedViews() {
        sortCache.removeAll(keepingCapacity: false)
    }

    func computeSortedChildren(of dir: NodeID, by sort: ChildSort) -> [NodeID] {
        var ids = visibleChildren(dir)
        let asc = sort.ascending
        switch sort.key {
        case .size:
            let keys = ids.map { allocatedSize($0) }
            ids = FileTree.sortedByKey(ids, keys, ascending: asc)
        case .itemCount:
            let keys = ids.map { cItemCount.base[Int($0)] }
            ids = FileTree.sortedByKey(ids, keys, ascending: asc)
        case .modified:
            let keys = ids.map { cMtime.base[Int($0)] }
            ids = FileTree.sortedByKey(ids, keys, ascending: asc)
        case .name:
            ids.sort { a, b in
                let c = FileTree.compareNames(nameBytes(a), nameBytes(b))
                if c != 0 { return asc ? c < 0 : c > 0 }
                return a < b
            }
        }
        return ids
    }

    static func sortedByKey<K: Comparable>(_ ids: [NodeID], _ keys: [K], ascending: Bool) -> [NodeID] {
        var idx = Array(ids.indices)
        idx.sort { i, j in
            if keys[i] != keys[j] { return ascending ? keys[i] < keys[j] : keys[i] > keys[j] }
            return ids[i] < ids[j]
        }
        return idx.map { ids[$0] }
    }

    /// Finder-like name order: ASCII letters compared case-insensitively, runs of ASCII digits
    /// compared by numeric value ("file2" before "file10"), other bytes by value; ties broken
    /// by the raw bytes. Returns -1, 0 or 1.
    public static func compareNames(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Int {
        @inline(__always) func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        @inline(__always) func fold(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 0x20 : c }
        var i = 0, j = 0
        let n = a.count, m = b.count
        while i < n && j < m {
            let ca = a[i], cb = b[j]
            if isDigit(ca) && isDigit(cb) {
                var si = i, sj = j
                while si < n && a[si] == 0x30 { si += 1 }
                while sj < m && b[sj] == 0x30 { sj += 1 }
                var ei = si, ej = sj
                while ei < n && isDigit(a[ei]) { ei += 1 }
                while ej < m && isDigit(b[ej]) { ej += 1 }
                let la = ei - si, lb = ej - sj
                if la != lb { return la < lb ? -1 : 1 }
                for k in 0 ..< la where a[si + k] != b[sj + k] { return a[si + k] < b[sj + k] ? -1 : 1 }
                i = ei
                j = ej
                continue
            }
            let fa = fold(ca), fb = fold(cb)
            if fa != fb { return fa < fb ? -1 : 1 }
            i += 1
            j += 1
        }
        if i < n { return 1 }
        if j < m { return -1 }
        if a.elementsEqual(b) { return 0 }
        return a.lexicographicallyPrecedes(b) ? -1 : 1
    }
}
