import Dispatch

/// Size-descending child order without moving nodes (P2-01).
///
/// One 32-bit entry per node, grouped by parent: `order[firstChild[d] + k]` is the ID of the
/// k-th largest child of directory `d` (ties broken by ascending ID, so the order is
/// deterministic). Tombstoned children sort after every visible child, so a consumer walking
/// a group stops at the first tombstone (P2-04). Slot 0 holds the root. Because the slots
/// reuse each directory's child block range, no separate offsets are needed. Sizes are the
/// store's counted sizes.
public struct SizeOrder: Sendable {
    public private(set) var order: [UInt32]

    public var bytes: Int { order.count * 4 }

    /// Children of `dir` in size-descending order.
    @inline(__always)
    public func sortedChildren(of dir: NodeID, in tree: FileTree) -> ArraySlice<UInt32> {
        order[tree.children(dir)]
    }

    /// Groups larger than this are sorted with an internal parallel sort and merge.
    public static let bigGroupThreshold = 65_536

    public init(tree: FileTree, parallel: Bool = true) {
        let n = tree.count
        let flagsPtr = tree.cFlags.base
        var order = [UInt32](repeating: 0, count: n)
        // Identity first (each slot holds the node with that ID), then sort each group in place.
        order.withUnsafeMutableBufferPointer { buf in
            for i in 0 ..< n { buf[i] = UInt32(i) }
        }

        // Collect directories with 2+ children.
        var small: [UInt32] = []
        var big: [UInt32] = []
        for d in 0 ..< n where tree.childCount[d] > 1 {
            if Int(tree.childCount[d]) > SizeOrder.bigGroupThreshold { big.append(UInt32(d)) } else { small.append(UInt32(d)) }
        }

        tree.size.withUnsafeBufferPointer { sizes in
            tree.firstChild.withUnsafeBufferPointer { first in
                tree.childCount.withUnsafeBufferPointer { counts in
                    order.withUnsafeMutableBufferPointer { ord in
                        let ordPtr = ord.baseAddress!
                        let sizePtr = sizes.baseAddress!
                        let key = SortKey(sizes: sizePtr, flags: flagsPtr)

                        // Big groups: one at a time, each with an internal parallel sort.
                        for d in big {
                            let start = Int(first[Int(d)])
                            let len = Int(counts[Int(d)])
                            SizeOrder.sortGroupParallel(ordPtr + start, len, key, parallel: parallel)
                        }

                        // Small groups: many in parallel, dynamic chunks.
                        let chunk = 2_048
                        let chunks = (small.count + chunk - 1) / chunk
                        small.withUnsafeBufferPointer { dirs in
                            let work: (Int) -> Void = { c in
                                let lo = c * chunk
                                let hi = min(lo + chunk, dirs.count)
                                for k in lo ..< hi {
                                    let d = Int(dirs[k])
                                    SizeOrder.sortGroup(ordPtr + Int(first[d]), Int(counts[d]), key)
                                }
                            }
                            if parallel {
                                parallelFor(chunks, work)
                            } else {
                                for c in 0 ..< chunks { work(c) }
                            }
                        }
                    }
                }
            }
        }
        self.order = order
    }

    /// Sort key: visible before tombstoned, then size descending, then ID ascending.
    struct SortKey {
        let sizes: UnsafePointer<UInt64>
        let flags: UnsafePointer<UInt16>

        @inline(__always) func before(_ a: UInt32, _ b: UInt32) -> Bool {
            let ta = flags[Int(a)] & NodeFlags.tombstone.rawValue, tb = flags[Int(b)] & NodeFlags.tombstone.rawValue
            if ta != tb { return ta == 0 }
            let sa = sizes[Int(a)], sb = sizes[Int(b)]
            return sa > sb || (sa == sb && a < b)
        }
    }

    static func sortGroup(_ base: UnsafeMutablePointer<UInt32>, _ len: Int, _ key: SortKey) {
        var buf = UnsafeMutableBufferPointer(start: base, count: len)
        buf.sort { key.before($0, $1) }
    }

    /// Moves `child` to its correct place inside the group of `dir` after its size or
    /// tombstone state changed (P2-01: only the sibling groups along the ancestor chain are
    /// re-sorted after a mutation). The rest of the group must already be in order.
    mutating func reposition(child: NodeID, in dir: NodeID, tree: FileTree) {
        let range = tree.children(dir)
        guard range.count > 1 else { return }
        let key = SortKey(sizes: tree.cSize.base, flags: tree.cFlags.base)
        order.withUnsafeMutableBufferPointer { ord in
            let base = ord.baseAddress! + range.lowerBound
            let len = range.count
            var at = 0
            while at < len && base[at] != child { at += 1 }
            guard at < len else { return }
            // Remove, then binary-search the insertion point among the remaining len - 1.
            if at < len - 1 { (base + at).update(from: base + at + 1, count: len - 1 - at) }
            var lo = 0, hi = len - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if key.before(base[mid], child) { lo = mid + 1 } else { hi = mid }
            }
            if lo < len - 1 { (base + lo + 1).update(from: base + lo, count: len - 1 - lo) }
            base[lo] = child
        }
    }

    /// Sorts one large group by sorting slices in parallel and merging pairwise.
    static func sortGroupParallel(_ base: UnsafeMutablePointer<UInt32>, _ len: Int, _ key: SortKey, parallel: Bool) {
        guard parallel else { sortGroup(base, len, key); return }
        let slices = 16
        let per = (len + slices - 1) / slices
        parallelFor(slices) { s in
            let lo = s * per
            let hi = min(lo + per, len)
            if hi > lo { sortGroup(base + lo, hi - lo, key) }
        }
        // Pairwise merge rounds through a scratch buffer.
        let scratch = UnsafeMutablePointer<UInt32>.allocate(capacity: len)
        defer { scratch.deallocate() }
        var src = base
        var dst = scratch
        var width = per
        while width < len {
            let pairs = (len + 2 * width - 1) / (2 * width)
            let s = src, d = dst, w = width
            parallelFor(pairs) { p in
                let lo = p * 2 * w
                let mid = min(lo + w, len)
                let hi = min(lo + 2 * w, len)
                var i = lo, j = mid, k = lo
                while i < mid && j < hi {
                    if key.before(s[j], s[i]) { d[k] = s[j]; j += 1 } else { d[k] = s[i]; i += 1 }
                    k += 1
                }
                while i < mid { d[k] = s[i]; i += 1; k += 1 }
                while j < hi { d[k] = s[j]; j += 1; k += 1 }
            }
            swap(&src, &dst)
            width *= 2
        }
        if src != base { base.update(from: src, count: len) }
    }
}
