import Synchronization

// MARK: Mutation gate (P2-02)

/// A reader's registration with the gate. Readers check `isCancelled` often and stop early;
/// a result is only valid if `MutationGate.isCurrent(token.generation)` still holds.
public final class ReadToken: Sendable {
    public let generation: UInt64
    let cancelled = Atomic<Bool>(false)
    let id: Int

    init(generation: UInt64, id: Int) {
        self.generation = generation
        self.id = id
    }

    public var isCancelled: Bool { cancelled.load(ordering: .acquiring) }
}

/// After finalize the store is read-only except through this gate. A mutation cancels every
/// in-flight reader (treemap layout, render), waits for them to call `endRead`, mutates on the
/// main actor and bumps the generation. Results from an older generation must be discarded.
///
/// Main-actor code may read the store directly without a token: mutations run synchronously
/// on the main actor, so they never overlap with it.
public final class MutationGate: Sendable {
    private struct State {
        var generation: UInt64 = 0
        var nextID = 0
        var active: [Int: ReadToken] = [:]
        var pendingMutations = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    public init() {}

    public var generation: UInt64 { state.withLock { $0.generation } }

    public func isCurrent(_ generation: UInt64) -> Bool { state.withLock { $0.generation == generation } }

    /// Number of registered readers (for tests and diagnostics).
    public var activeReaders: Int { state.withLock { $0.active.count } }

    /// Registers an off-main reader. Returns nil while a mutation is pending or running: the
    /// reader must not touch the store and should retry after the mutation (new generation).
    public func beginRead() -> ReadToken? {
        state.withLock { s in
            guard s.pendingMutations == 0 else { return nil }
            let t = ReadToken(generation: s.generation, id: s.nextID)
            s.nextID += 1
            s.active[t.id] = t
            return t
        }
    }

    /// Ends a read. Every successful `beginRead` must be balanced, cancelled or not.
    public func endRead(_ token: ReadToken) {
        let resume: [CheckedContinuation<Void, Never>] = state.withLock { s in
            s.active.removeValue(forKey: token.id)
            guard s.active.isEmpty, !s.waiters.isEmpty else { return [] }
            defer { s.waiters.removeAll() }
            return s.waiters
        }
        for c in resume { c.resume() }
    }

    /// Runs `body` as a read; returns nil if the gate refused the read (mutation pending).
    public func read<R>(_ body: (ReadToken) throws -> R) rethrows -> R? {
        guard let t = beginRead() else { return nil }
        defer { endRead(t) }
        return try body(t)
    }

    /// Cancels in-flight readers, waits for them to stop, then runs `body` on the main actor
    /// and bumps the generation.
    @MainActor
    public func mutate<R>(_ tree: FileTree, _ body: (TreeMutator) throws -> R) async rethrows -> R {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { s -> Bool in
                s.pendingMutations += 1
                for t in s.active.values { t.cancelled.store(true, ordering: .releasing) }
                if s.active.isEmpty { return true }
                s.waiters.append(cont)
                return false
            }
            if resumeNow { cont.resume() }
        }
        defer {
            state.withLock { s in
                s.pendingMutations -= 1
                s.generation &+= 1
            }
        }
        return try body(TreeMutator(tree: tree))
    }
}

/// The mutation API, available only inside `MutationGate.mutate`.
public struct TreeMutator {
    let tree: FileTree

    /// Soft delete (P1-20): see `FileTree.detach`.
    @discardableResult
    public func detach(_ node: NodeID) -> MutationEffect { tree.detach(node) }

    /// Undo of a soft delete: see `FileTree.reattach`.
    @discardableResult
    public func reattach(_ node: NodeID) -> MutationEffect { tree.reattach(node) }
}

/// What a detach or reattach changed.
public struct MutationEffect: Sendable {
    public let node: NodeID
    /// Change of the root's counted total (negative for a detach that frees space).
    public let rootDelta: Int64
    /// Hard link groups whose owner moved: (group index, old owner, new owner).
    public let ownerChanges: [(group: Int, from: NodeID, to: NodeID)]
}

// MARK: Detach and reattach

extension FileTree {
    /// Adds deltas to the ancestors of `node` (not `node` itself), walking up and stopping
    /// after the first tombstoned ancestor: totals above a tombstone already exclude it.
    /// Repositions every changed node in its parent's `sizeOrder` group. Returns the last
    /// node updated.
    @discardableResult
    func propagate(above node: NodeID, size ds: Int64, logical dl: Int64, items di: Int64) -> NodeID {
        var cur = node
        var last = node
        while true {
            let p = cParent.base[Int(cur)]
            if p == FileTree.noParent { break }
            let i = Int(p)
            cSize.base[i] = UInt64(bitPattern: Int64(bitPattern: cSize.base[i]) &+ ds)
            cLogical.base[i] = UInt64(bitPattern: Int64(bitPattern: cLogical.base[i]) &+ dl)
            cItemCount.base[i] = UInt32(truncatingIfNeeded: Int64(cItemCount.base[i]) &+ di)
            last = p
            if isTombstoned(p) { break }
            cur = p
        }
        if sizeOrder != nil && (ds != 0) {
            var c = node
            while c != last {
                let p = cParent.base[Int(c)]
                sizeOrder!.reposition(child: c, in: p, tree: self)
                c = p
            }
            let p = cParent.base[Int(last)]
            if p != FileTree.noParent { sizeOrder!.reposition(child: last, in: p, tree: self) }
        }
        return last
    }

    /// Sets the counted size of one hard-linked file and its owner flag, keeping ancestors,
    /// extension stats and `sizeOrder` consistent.
    func setHardLinkOwnership(_ file: NodeID, owner: Bool, allocated: UInt64) {
        let i = Int(file)
        let oldSize = cSize.base[i], oldLogical = countedLogical(i)
        if owner { setFlag(file, .hardLinkOwner) } else { clearFlag(file, .hardLinkOwner) }
        let newSize: UInt64 = owner ? allocated : 0
        cSize.base[i] = newSize
        let newLogical = countedLogical(i)
        let ds = Int64(bitPattern: newSize &- oldSize), dl = Int64(bitPattern: newLogical &- oldLogical)
        guard ds != 0 || dl != 0 else { return }
        let visible = isVisible(file)
        // A detached file's own bytes already left every ancestor's total when it was detached,
        // so only its own column changes. (An ancestor that is detached stops `propagate`.)
        if !isTombstoned(file) { propagate(above: file, size: ds, logical: dl, items: 0) }
        if visible, extensionStats != nil {
            extensionStats!.bytes[Int(cExt.base[i])] = UInt64(bitPattern: Int64(bitPattern: extensionStats!.bytes[Int(cExt.base[i])]) &+ ds)
        }
    }

    /// Re-runs the owner rule for one group over its visible links. When no link is visible the
    /// owner stays put (its bytes leave the totals with its detached subtree).
    func settleOwner(group g: Int) -> (from: NodeID, to: NodeID)? {
        let group = hardLinks.groups[g]
        let visible = group.links.filter { isVisible($0) }
        guard !visible.isEmpty else { return nil }
        let best = visible.count == 1 ? 0 : HardLinkOwnerRule.owner(amongPaths: visible.map { pathBytes(of: $0) })!
        let newOwner = visible[best]
        guard newOwner != group.owner else { return nil }
        let old = group.owner
        setHardLinkOwnership(old, owner: false, allocated: group.allocated)
        setHardLinkOwnership(newOwner, owner: true, allocated: group.allocated)
        hardLinks.groups[g].owner = newOwner
        return (old, newOwner)
    }

    /// Visits the visible part of a subtree (nested tombstones are skipped), root included.
    func forEachVisibleInSubtree(_ root: NodeID, _ body: (NodeID) -> Void) {
        var stack: [NodeID] = [root]
        while let n = stack.popLast() {
            body(n)
            if cFlags.base[Int(n)] & FileTree.directoryFlag != 0 {
                for c in children(n) where !isTombstoned(NodeID(c)) { stack.append(NodeID(c)) }
            }
        }
    }

    /// Adds (sign +1) or removes (sign -1) a subtree's regular files from the extension
    /// stats and returns the hard link groups it touches.
    func applySubtreeToStats(_ root: NodeID, sign: Int64) -> Set<Int> {
        var groups = Set<Int>()
        let fileMask = NodeFlags.directory.rawValue | NodeFlags.symlink.rawValue | NodeFlags.special.rawValue
        forEachVisibleInSubtree(root) { n in
            let i = Int(n)
            let f = cFlags.base[i]
            if f & NodeFlags.hardLink.rawValue != 0, let g = hardLinks.group(of: n) { groups.insert(g) }
            guard f & fileMask == 0, extensionStats != nil else { return }
            if sign > 0 {
                extensionStats!.add(ext: cExt.base[i], bytes: cSize.base[i], files: 1)
            } else {
                extensionStats!.subtract(ext: cExt.base[i], bytes: cSize.base[i], files: 1)
            }
        }
        return groups
    }

    /// Soft delete (P1-20): tombstones `node`, subtracts its totals from every ancestor and
    /// from the extension stats, then re-runs the owner rule for the hard link groups inside
    /// and re-sorts only the sibling groups along the ancestor chains. Nodes stay in the store.
    /// Cost: depth plus subtree size. Use through `MutationGate.mutate` after finalize.
    @discardableResult
    func detach(_ node: NodeID) -> MutationEffect {
        precondition(node != 0, "the root cannot be detached")
        precondition(isVisible(node), "node is already detached")
        let rootBefore = Int64(bitPattern: cSize.base[0])
        let i = Int(node)
        setFlag(node, .tombstone)
        tombstoneCount += 1
        propagate(above: node, size: -Int64(bitPattern: cSize.base[i]), logical: -Int64(bitPattern: ownLogical(i)),
                  items: -(Int64(cItemCount.base[i]) + 1))
        if sizeOrder != nil { sizeOrder!.reposition(child: node, in: cParent.base[i], tree: self) }
        // The subtree is invisible now, so collect it explicitly (forEachVisible starts at node).
        let groups = applySubtreeToStats(node, sign: -1)
        let changes = groups.sorted().compactMap { g in settleOwner(group: g).map { (g, $0.from, $0.to) } }
        finishMutation()
        return MutationEffect(node: node, rootDelta: Int64(bitPattern: cSize.base[0]) - rootBefore, ownerChanges: changes)
    }

    /// Reverses `detach`: clears the tombstone, adds the totals back, re-runs the owner rule.
    /// A detach followed by a reattach restores the exact prior state.
    @discardableResult
    func reattach(_ node: NodeID) -> MutationEffect {
        precondition(node != 0 && isTombstoned(node), "node is not a detached subtree root")
        let i = Int(node)
        precondition(isVisible(cParent.base[i]), "reattach the enclosing detached subtree first")
        let rootBefore = Int64(bitPattern: cSize.base[0])
        clearFlag(node, .tombstone)
        tombstoneCount -= 1
        propagate(above: node, size: Int64(bitPattern: cSize.base[i]), logical: Int64(bitPattern: ownLogical(i)),
                  items: Int64(cItemCount.base[i]) + 1)
        if sizeOrder != nil { sizeOrder!.reposition(child: node, in: cParent.base[i], tree: self) }
        let groups = applySubtreeToStats(node, sign: 1)
        let changes = groups.sorted().compactMap { g in settleOwner(group: g).map { (g, $0.from, $0.to) } }
        finishMutation()
        return MutationEffect(node: node, rootDelta: Int64(bitPattern: cSize.base[0]) - rootBefore, ownerChanges: changes)
    }

    /// Logical bytes a node contributes to its ancestors: the rolled-up value for a folder, the
    /// counted value for a file (zero for a hard link that is not its group's owner).
    private func ownLogical(_ i: Int) -> UInt64 {
        cFlags.base[i] & FileTree.directoryFlag != 0 ? cLogical.base[i] : countedLogical(i)
    }

    private func finishMutation() {
        revision &+= 1
        invalidateSortedViews()
    }
}
