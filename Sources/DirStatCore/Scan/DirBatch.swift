import Foundation

/// One entry of a completed directory listing, as produced by a scanner worker.
struct BatchEntry {
    var nameStart: UInt32
    var nameLength: UInt16
    /// `NodeFlags` raw value, final except for `hardLinkOwner` (decided at merge).
    var flags: UInt16
    var ext: UInt16
    var mtime: UInt32
    var allocated: UInt64
    var logical: UInt64
    /// Nonzero: a folder that a worker will list later; its batch carries this token.
    var token: UInt64
}

/// A regular file with more than one link, by entry index in its batch.
struct BatchLink {
    var entry: UInt32
    var linkCount: UInt32
    var device: Int32
    var fileID: UInt64
}

enum BatchOutcome: Sendable, Equatable {
    /// The listing completed; `entries` are the children.
    case listed
    /// Open or listing failed with this errno (P1-33).
    case inaccessible(Int32)
    /// `EDEADLK`: a cloud-only folder, never downloaded (P1-46).
    case cloudOnly
    /// The opened folder is on another device (fallback mount detection, P1-39).
    case otherVolume
    /// Gone, or swapped for a symlink or a file, between listing and descending (P1-48).
    case vanished
}

/// One directory's complete listing, handed from a worker to the main actor (P1-01).
/// A half-read listing is never sent.
struct DirBatch: @unchecked Sendable {
    var generation: UInt64
    var token: UInt64
    var outcome: BatchOutcome
    var entries: [BatchEntry] = []
    var names: [UInt8] = []
    var links: [BatchLink] = []
    /// Entries dropped because they vanished mid-listing (P1-48).
    var droppedEntries = 0
    var mountPoints = 0
    var cloudOnlyFolders = 0
    /// Files whose allocated size was estimated (P1-38).
    var approximate = 0

    var cost: Int { max(entries.count, 1) }
}

/// Bounded FIFO handoff from workers to the main actor (P2-03). Workers block in `push` while
/// it is full; the queue always admits a batch when empty, so one huge directory cannot wedge
/// it. After `cancel()` pushes return false immediately and the batch is dropped.
final class HandoffQueue: @unchecked Sendable {
    private let cond = NSCondition()
    private var items: [DirBatch] = []
    private var head = 0
    private var queuedCost = 0
    private var cancelled = false
    let maxCost: Int
    let maxBatches: Int
    /// Number of pushes that had to wait (backpressure events), for diagnostics and tests.
    private(set) var blockedPushes = 0
    private(set) var peakCost = 0

    init(maxCost: Int, maxBatches: Int) {
        self.maxCost = max(maxCost, 1)
        self.maxBatches = max(maxBatches, 1)
    }

    /// Blocks while full. Returns false when the scan was cancelled (the batch is dropped).
    func push(_ batch: DirBatch) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        var waited = false
        while !cancelled && head < items.count
            && (queuedCost + batch.cost > maxCost || items.count - head >= maxBatches) {
            if !waited { blockedPushes += 1; waited = true }
            cond.wait()
        }
        if cancelled { return false }
        items.append(batch)
        queuedCost += batch.cost
        peakCost = max(peakCost, queuedCost)
        return true
    }

    /// Non-blocking pop of the oldest batch.
    func pop() -> DirBatch? {
        cond.lock()
        defer { cond.unlock() }
        guard head < items.count else { return nil }
        let b = items[head]
        items[head] = DirBatch(generation: 0, token: 0, outcome: .vanished)
        head += 1
        queuedCost -= b.cost
        if head > 1024 && head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        cond.broadcast()
        return b
    }

    var backlog: (batches: Int, cost: Int) {
        cond.lock()
        defer { cond.unlock() }
        return (items.count - head, queuedCost)
    }

    func cancel() {
        cond.lock()
        cancelled = true
        cond.broadcast()
        cond.unlock()
    }

    /// Drops everything still queued (after the scan ended).
    func removeAll() {
        cond.lock()
        items.removeAll()
        head = 0
        queuedCost = 0
        cond.broadcast()
        cond.unlock()
    }
}

/// One folder to list: its token and its path relative to the scan root.
struct WorkItem {
    var token: UInt64
    /// Relative path bytes without a trailing NUL ("" is the root).
    var path: [UInt8]
    var isFirmlink: Bool
}

/// Shared LIFO stack of folders to list. `outstanding` counts folders queued or being listed;
/// the workers finish when it reaches zero.
final class WorkStack: @unchecked Sendable {
    private let cond = NSCondition()
    private var stack: [WorkItem] = []
    private var outstanding = 0
    private var waiting = 0
    private var cancelled = false

    func push(_ items: [WorkItem]) {
        guard !items.isEmpty else { return }
        cond.lock()
        stack.append(contentsOf: items)
        outstanding += items.count
        for _ in 0 ..< min(items.count, waiting) { cond.signal() }
        cond.unlock()
    }

    /// Blocking pop. nil means the scan is finished or cancelled.
    func pop() -> WorkItem? {
        cond.lock()
        defer { cond.unlock() }
        while stack.isEmpty && outstanding > 0 && !cancelled {
            waiting += 1
            cond.wait()
            waiting -= 1
        }
        if cancelled { return nil }
        return stack.popLast()
    }

    func done() {
        cond.lock()
        outstanding -= 1
        if outstanding == 0 { cond.broadcast() }
        cond.unlock()
    }

    func cancel() {
        cond.lock()
        cancelled = true
        stack.removeAll()
        cond.broadcast()
        cond.unlock()
    }

    var isFinished: Bool {
        cond.lock()
        defer { cond.unlock() }
        return outstanding == 0
    }
}
