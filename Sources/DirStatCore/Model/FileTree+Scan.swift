import Dispatch

/// Timings of one finalize pass, in milliseconds.
public struct FinalizeTimings: Sendable {
    public var hardLinks = 0.0
    public var sizeOrder = 0.0
    public var extensionStats = 0.0
    public var total = 0.0
    public var ownersMoved = 0
}

extension FileTree {
    // MARK: Merge (main actor, during a scan)

    /// Merges one completed directory listing as `dir`'s contiguous child block, rolls its
    /// direct-file bytes and counts up to every ancestor (P1-02) and updates the directory
    /// states and pending-descendant counters (P1-03). `register` receives each child folder
    /// that will be listed later, with its new node ID.
    /// Returns the number of nodes appended.
    @discardableResult
    func mergeListing(dir: NodeID, batch: DirBatch, register: (UInt64, NodeID) -> Void) -> Int {
        let d = Int(dir)
        precondition(cFlags.base[d] & (FileTree.directoryFlag | NodeFlags.listed.rawValue) == FileTree.directoryFlag,
                     "merge into a node that is not a pending directory")
        let first = count
        let n = batch.entries.count
        var fileBytes: UInt64 = 0
        var fileLogical: UInt64 = 0
        var listable: Int64 = 0
        batch.names.withUnsafeBytes { names in
            batch.entries.withUnsafeBufferPointer { entries in
                for e in entries {
                    let isDir = e.flags & FileTree.directoryFlag != 0
                    let nb = UnsafeRawBufferPointer(rebasing: names[Int(e.nameStart) ..< Int(e.nameStart) + Int(e.nameLength)])
                    let id = appendNode(parent: dir, nameBytes: nb, flags: e.flags, size: isDir ? 0 : e.allocated,
                                        logical: isDir ? 0 : e.logical, ext: e.ext, mtime: e.mtime)
                    if !isDir {
                        fileBytes &+= e.allocated
                        fileLogical &+= e.logical
                    }
                    if e.token != 0 {
                        listable += 1
                        register(e.token, id)
                    }
                }
            }
        }
        // Hard links: the first link seen carries the bytes until finalize settles the owner.
        for l in batch.links {
            let id = NodeID(first + Int(l.entry))
            let i = Int(id)
            let isFirst = hardLinks.add(node: id, device: l.device, fileID: l.fileID, allocated: cSize.base[i],
                                      logical: cLogical.base[i], linkCount: l.linkCount)
            if isFirst {
                cFlags.base[i] |= NodeFlags.hardLinkOwner.rawValue
            } else {
                fileBytes &-= cSize.base[i]
                fileLogical &-= cLogical.base[i]
                cSize.base[i] = 0
            }
        }
        cChildCount.base[d] = UInt32(n)
        cFirstChild.base[d] = n > 0 ? UInt32(first) : 0
        cFlags.base[d] |= NodeFlags.listed.rawValue
        cSize.base[d] &+= fileBytes
        cLogical.base[d] &+= fileLogical
        cItemCount.base[d] &+= UInt32(n)
        if listable > 0 { pendingCounts[dir] = UInt32(listable) } else { cFlags.base[d] |= NodeFlags.complete.rawValue }
        rollUpward(from: dir, size: fileBytes, logical: fileLogical, items: UInt32(n), pendingDelta: listable - 1)
        revision &+= 1
        return n
    }

    /// Resolves a pending directory whose listing produced no children: `extra` says why
    /// (inaccessible, cloud-only, other volume). It becomes listed and complete.
    func mergeLeaf(dir: NodeID, extra: NodeFlags, errno: Int32 = 0) {
        let d = Int(dir)
        cFlags.base[d] |= extra.rawValue | NodeFlags.listed.rawValue | NodeFlags.complete.rawValue
        if extra.contains(.inaccessible) { inaccessibleErrno[dir] = errno }
        rollUpward(from: dir, size: 0, logical: 0, items: 0, pendingDelta: -1)
        revision &+= 1
    }

    /// A pending directory vanished before it could be listed (P1-48): it is tombstoned, so
    /// no consumer sees it, and removed from its ancestors' item counts.
    func mergeVanished(dir: NodeID) {
        let d = Int(dir)
        cFlags.base[d] |= NodeFlags.tombstone.rawValue | NodeFlags.listed.rawValue | NodeFlags.complete.rawValue
        tombstoneCount += 1
        var p = cParent.base[d]
        while p != FileTree.noParent {
            cItemCount.base[Int(p)] &-= 1
            p = cParent.base[Int(p)]
        }
        rollUpward(from: dir, size: 0, logical: 0, items: 0, pendingDelta: -1)
        revision &+= 1
    }

    /// Adds a merged block's totals to every ancestor of `dir` and applies `pendingDelta` to
    /// their pending counters, completing those that reach zero.
    private func rollUpward(from dir: NodeID, size: UInt64, logical: UInt64, items: UInt32, pendingDelta: Int64) {
        var p = cParent.base[Int(dir)]
        while p != FileTree.noParent {
            let i = Int(p)
            cSize.base[i] &+= size
            cLogical.base[i] &+= logical
            cItemCount.base[i] &+= items
            if pendingDelta != 0, let c = pendingCounts[p] {
                let v = Int64(c) + pendingDelta
                if v <= 0 {
                    pendingCounts.removeValue(forKey: p)
                    cFlags.base[i] |= NodeFlags.complete.rawValue
                } else {
                    pendingCounts[p] = UInt32(v)
                }
            }
            p = cParent.base[i]
        }
    }

    /// Ended early (P1-08): flags folders that were never listed as `incomplete` and gives
    /// every ancestor `containsIncomplete`.
    func markIncomplete(_ nodes: [NodeID]) {
        for n in nodes {
            setFlag(n, .incomplete)
            var p = cParent.base[Int(n)]
            while p != FileTree.noParent {
                if nodeFlags(p).contains(.containsIncomplete) { break }
                setFlag(p, .containsIncomplete)
                p = cParent.base[Int(p)]
            }
        }
        revision &+= 1
    }

    /// True when the root and every folder below it are listed.
    public var isScanComplete: Bool { nodeFlags(0).contains(.complete) }

    // MARK: Finalize

    /// Finalize, for complete and partial scans alike (P1-02, P2-01, P2-09): settles hard link
    /// owners, builds `sizeOrder` in parallel, builds `ExtensionStats` and freezes the palette.
    /// No renumbering. The root total does not change (ownership moves are zero-sum).
    @discardableResult
    public func finalize() -> FinalizeTimings {
        precondition(!isFinalized, "already finalized")
        var t = FinalizeTimings()
        let t0 = DispatchTime.now().uptimeNanoseconds
        func ms(_ from: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - from) / 1e6 }

        var s = DispatchTime.now().uptimeNanoseconds
        t.ownersMoved = settleAllHardLinkOwners()
        t.hardLinks = ms(s)

        s = DispatchTime.now().uptimeNanoseconds
        sizeOrder = SizeOrder(tree: self)
        t.sizeOrder = ms(s)

        s = DispatchTime.now().uptimeNanoseconds
        extensionStats = ExtensionStats(tree: self)
        t.extensionStats = ms(s)

        // Shrink the side table to what a partial scan still needs (it never shrinks on removal).
        pendingCounts = pendingCounts.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: pendingCounts.map { ($0.key, $0.value) })
        invalidateSortedViews()
        revision &+= 1
        isFinalized = true
        t.total = ms(t0)
        return t
    }

    /// Applies the owner rule to every group. Owners are computed in parallel (path building
    /// is read-only), then moved serially.
    func settleAllHardLinkOwners() -> Int {
        let groups = hardLinks.groups
        guard !groups.isEmpty else { return 0 }
        let best = UnsafeMutableBufferPointer<NodeID>.allocate(capacity: groups.count)
        best.initialize(repeating: FileTree.noParent)
        defer { best.deallocate() }
        let chunk = 256
        let chunks = (groups.count + chunk - 1) / chunk
        groups.withUnsafeBufferPointer { gs in
            parallelFor(chunks) { c in
                for g in c * chunk ..< min((c + 1) * chunk, gs.count) {
                    let visible = gs[g].links.filter { self.isVisible($0) }
                    guard !visible.isEmpty else { continue }
                    let k = visible.count == 1 ? 0 : HardLinkOwnerRule.owner(amongPaths: visible.map { self.pathBytes(of: $0) })!
                    best[g] = visible[k]
                }
            }
        }
        var moved = 0
        for g in 0 ..< groups.count where best[g] != FileTree.noParent && best[g] != groups[g].owner {
            setHardLinkOwnership(groups[g].owner, owner: false, allocated: groups[g].allocated)
            setHardLinkOwnership(best[g], owner: true, allocated: groups[g].allocated)
            hardLinks.groups[g].owner = best[g]
            moved += 1
        }
        return moved
    }
}
