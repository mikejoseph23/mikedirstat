import Dispatch

/// Size-descending child order without moving nodes (P2-01).
///
/// One 32-bit entry per node, grouped by parent: `order[firstChild[d] + k]` is the ID of the
/// k-th largest child of directory `d` (ties broken by ascending ID, so the order is
/// deterministic). Slot 0 holds the root. Because the slots reuse each directory's child
/// block range, no separate offsets are needed.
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

                        // Big groups: one at a time, each with an internal parallel sort.
                        for d in big {
                            let start = Int(first[Int(d)])
                            let len = Int(counts[Int(d)])
                            SizeOrder.sortGroupParallel(ordPtr + start, len, sizePtr, parallel: parallel)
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
                                    SizeOrder.sortGroup(ordPtr + Int(first[d]), Int(counts[d]), sizePtr)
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

    @inline(__always)
    static func before(_ a: UInt32, _ b: UInt32, _ sizes: UnsafePointer<UInt64>) -> Bool {
        let sa = sizes[Int(a)], sb = sizes[Int(b)]
        return sa > sb || (sa == sb && a < b)
    }

    static func sortGroup(_ base: UnsafeMutablePointer<UInt32>, _ len: Int, _ sizes: UnsafePointer<UInt64>) {
        var buf = UnsafeMutableBufferPointer(start: base, count: len)
        buf.sort { before($0, $1, sizes) }
    }

    /// Sorts one large group by sorting slices in parallel and merging pairwise.
    static func sortGroupParallel(_ base: UnsafeMutablePointer<UInt32>, _ len: Int, _ sizes: UnsafePointer<UInt64>, parallel: Bool) {
        guard parallel else { sortGroup(base, len, sizes); return }
        let slices = 16
        let per = (len + slices - 1) / slices
        parallelFor(slices) { s in
            let lo = s * per
            let hi = min(lo + per, len)
            if hi > lo { sortGroup(base + lo, hi - lo, sizes) }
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
                    if before(s[j], s[i], sizes) { d[k] = s[j]; j += 1 } else { d[k] = s[i]; i += 1 }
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
