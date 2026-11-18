import Darwin
import Foundation
import Synchronization

/// Scanner configuration.
public struct ScanOptions: Sendable {
    /// Worker threads: min(8, performance cores), at least 2 (architecture decisions, "Concurrency").
    public var workerCount = ScanOptions.defaultWorkerCount
    /// Handoff queue bound, in entries (P2-03). A batch of one empty folder costs 1.
    public var queueCapacityEntries = 262_144
    /// Handoff queue bound, in batches.
    public var queueCapacityBatches = 8_192
    /// Store capacity in nodes (address space reservation).
    public var nodeCapacity = FileTree.defaultCapacity
    /// Test hook, called on the worker thread before each folder is opened, with the folder's
    /// path relative to the root. Return 0 to proceed, or an errno to simulate a failed open
    /// (`EDEADLK` simulates a cloud-only folder). A hook that sleeps simulates a worker
    /// stuck in a system call.
    public var openHook: (@Sendable (String) -> Int32)?
    /// Test hook, called on the worker thread after a folder's listing was read, with the folder's
    /// path relative to the root. Return 0 to keep the listing, or an errno to simulate a listing
    /// that failed (`EDEADLK` simulates a cloud-only folder). The listing is then discarded whole.
    var listHook: (@Sendable (String) -> Int32)?
    /// Test switch: behave as if no entry returned its allocated size, to exercise the
    /// logical-size fallback (P1-38) on a volume that does report it.
    public var ignoreAllocatedSize = false

    public init() {}

    public static var defaultWorkerCount: Int {
        var perf: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let cores = sysctlbyname("hw.perflevel0.physicalcpu", &perf, &size, nil, 0) == 0 && perf > 0
            ? Int(perf) : ProcessInfo.processInfo.activeProcessorCount
        return max(2, min(8, cores))
    }
}

/// Why a scan ended (P1-08, P1-41). Everything except `completed` takes the same
/// "ended early" path: unlisted folders are flagged incomplete and finalize still runs.
public enum ScanEndReason: Sendable, Equatable {
    case completed
    /// The user pressed Stop.
    case stopped
    /// The root's volume was unmounted or stopped responding.
    case volumeDisconnected
    /// The root folder was deleted or moved away.
    case rootVanished

    public var isEarly: Bool { self != .completed }
}

/// Lock-free scan counters, written by the workers and readable from any thread.
final class ScanCounters: Sendable {
    let items = Atomic<Int>(0)
    let bytes = Atomic<Int>(0)
    let directories = Atomic<Int>(0)
    let privacy = Atomic<Int>(0)
    let permissions = Atomic<Int>(0)
    let otherErrors = Atomic<Int>(0)
    let changed = Atomic<Int>(0)
    let cloudOnly = Atomic<Int>(0)
    let otherVolumes = Atomic<Int>(0)
    let approximate = Atomic<Int>(0)
    let entryErrors = Atomic<Int>(0)
}

/// A snapshot of the scan's progress (P1-07).
public struct ScanProgress: Sendable {
    /// Entries listed by the workers (files, folders, links), including ones not merged yet.
    public var items = 0
    /// Allocated bytes listed so far (hard links counted per link; the tree has exact totals).
    public var bytes: UInt64 = 0
    /// Folders listed.
    public var directories = 0
    /// Folders refused with `EPERM` (privacy protection).
    public var inaccessiblePrivacy = 0
    /// Folders refused with `EACCES` (POSIX permissions).
    public var inaccessiblePermissions = 0
    /// Folders that failed with another errno.
    public var inaccessibleOther = 0
    /// Entries that vanished between listing and descending (P1-48).
    public var changedDuringScan = 0
    public var cloudOnlyFolders = 0
    /// Mount points found inside the root and not entered.
    public var otherVolumes = 0
    /// Files whose allocated size was estimated (P1-38).
    public var approximateSizes = 0
    /// A path a worker is listing right now (relative paths are joined to the root).
    public var currentPath = ""
    /// Nodes in the store (merged so far).
    public var nodesMerged = 0
    /// Batches waiting in the handoff queue.
    public var queuedBatches = 0
    public var elapsed: Double = 0
}
