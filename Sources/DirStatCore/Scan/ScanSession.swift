import Darwin
import Foundation

/// Main-thread merge statistics (P2-03).
public struct MergeStats: Sendable {
    public var ticks = 0
    public var batches = 0
    public var entries = 0
    /// Total main-actor time spent merging, in seconds.
    public var seconds = 0.0
    /// Longest single drain, in milliseconds.
    public var longestTickMs = 0.0
    /// Peak handoff queue backlog, in entries.
    public var peakBacklog = 0
    /// Worker pushes that had to wait on a full queue.
    public var blockedPushes = 0
}

/// One `drain` call's outcome.
public struct DrainReport: Sendable {
    public var batches = 0
    public var entries = 0
    public var milliseconds = 0.0
    /// Batches still queued when the time budget ran out.
    public var backlog = 0
    /// The scan has ended (completed or early); call `finalize()`.
    public var ended = false
}

/// The result of a finalized scan.
public struct ScanResult: Sendable {
    public let root: ScanRoot
    public let endReason: ScanEndReason
    /// True when every folder was listed (the root is complete).
    public let isComplete: Bool
    public let totalAllocated: UInt64
    public let totalLogical: UInt64
    /// Visible items below the root.
    public let itemCount: Int
    /// Nodes in the store, tombstones included.
    public let nodes: Int
    public let directoriesListed: Int
    /// Folders refused with `EPERM` (privacy protection, P1-33).
    public let inaccessiblePrivacy: Int
    /// Folders refused with `EACCES` (POSIX permissions).
    public let inaccessiblePermissions: Int
    public let inaccessibleOther: Int
    /// Entries that vanished during the scan (P1-48).
    public let changedDuringScan: Int
    public let cloudOnlyFolders: Int
    public let otherVolumes: Int
    /// Some allocated sizes were estimated from logical sizes (P1-38).
    public let sizesApproximate: Bool
    public let approximateFiles: Int
    /// Folders flagged `incomplete` (never listed because the scan ended early).
    public let incompleteFolders: Int
    public let hardLinkGroups: Int
    public let hardLinkGroupsWithUnseenLinks: Int
    /// Wall time from start to the end of the scan (before finalize), in seconds.
    public let scanSeconds: Double
    public let finalize: FinalizeTimings
    public let merge: MergeStats
    /// Workers still inside a system call when the scan ended (abandoned).
    public let abandonedWorkers: Int
}

/// One scan, owned by the main actor (P1-01): it resolves the root, runs the `ScanEngine`,
/// merges completed directory batches into `tree` on the progress timer, handles every way a
/// scan ends, and finalizes. The tree is readable from the moment `start()` returns.
///
/// Typical use: `start()`, then `drain()` on a timer until it reports `ended`, then
/// `finalize()`. `stop()` ends early at any time.
@MainActor
public final class ScanSession {
    public enum Phase: Sendable, Equatable {
        case ready
        case scanning
        case ended(ScanEndReason)
        case finalized(ScanEndReason)
    }

    public let root: ScanRoot
    public let tree: FileTree
    public let options: ScanOptions
    public private(set) var phase: Phase = .ready
    public private(set) var result: ScanResult?
    public private(set) var merge = MergeStats()

    /// Base drain budget per tick (about 8 ms), raised up to `maxDrainBudget` while a backlog exists.
    public static let baseDrainBudget = 0.008
    public static let maxDrainBudget = 0.050

    let engine: ScanEngine
    /// Folders found but not listed yet: token -> node. What is left at the end is incomplete.
    private var pendingTokens: [UInt64: NodeID] = [0: 0]
    private var drainBudget = ScanSession.baseDrainBudget
    private let activity = ActivityHolder()
    private var scanSeconds = 0.0
    private var abandoned = 0
    private var listed = 0
    private var privacy = 0, permissions = 0, otherInaccessible = 0, changed = 0, cloudOnly = 0, mounts = 0
    private var approximate = 0, incomplete = 0

    /// Resolves and opens the root. Throws `ScanRootError` for a missing root, a file, or a
    /// root that cannot be opened.
    public init(path: String, options: ScanOptions = ScanOptions()) throws {
        let root = try ScanRoot.resolve(path)
        var fd: Int32 = -1
        for _ in 0 ..< 4 {
            fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            if fd >= 0 || errno != EINTR { break }
        }
        if fd < 0 {
            let e = errno
            throw e == ENOENT ? ScanRootError.missing(path) : ScanRootError.inaccessible(path, errno: e)
        }
        self.root = root
        self.options = options
        tree = FileTree(rootPath: root.path, extensionTable: ExtensionTable(), capacity: options.nodeCapacity)
        if root.isPackage { tree.setFlag(0, .package) }
        engine = ScanEngine(root: root, rootFD: fd, options: options, extensions: tree.extensionTable)
    }

    deinit {
        // Idempotent: a finished scan already ended and closed its root.
        engine.requestEnd(.stopped)
        engine.closeRoot()
        activity.end()
    }

    /// Starts the workers and holds a user-initiated activity with idle sleep disabled until
    /// finalize (P1-12).
    public func start() {
        guard phase == .ready else { return }
        activity.begin(reason: "Scanning \(root.path)")
        phase = .scanning
        engine.start()
    }

    public var isScanning: Bool { phase == .scanning }

    /// The scan ended and waits for `finalize()`.
    public var hasEnded: Bool { if case .ended = phase { return true } else { return false } }

    // MARK: Draining

    /// Merges queued batches for up to `budget` seconds (default: adaptive, about 8 ms, raised
    /// while a backlog exists; P2-03), then checks whether the scan has ended.
    @discardableResult
    public func drain(budget: Double? = nil) -> DrainReport {
        var report = DrainReport()
        guard phase == .scanning else {
            report.ended = hasEnded
            return report
        }
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let deadline = t0 + UInt64((budget ?? drainBudget) * 1e9)
        while let b = engine.handoff.pop() {
            report.batches += 1
            report.entries += mergeBatch(b)
            if clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline { break }
        }
        let backlog = engine.handoff.backlog
        report.backlog = backlog.batches
        merge.peakBacklog = max(merge.peakBacklog, backlog.cost)
        drainBudget = backlog.batches > 0 ? min(drainBudget * 1.5, ScanSession.maxDrainBudget) : ScanSession.baseDrainBudget
        record(report: &report, since: t0)

        if tree.isScanComplete {
            finish(.completed)
        } else if let r = engine.endRequest {
            finish(r)
        } else if engine.workersFinished && engine.handoff.backlog.batches == 0 {
            // Defensive: every worker is done and nothing is queued, yet folders are pending.
            finish(.completed)
        }
        report.ended = hasEnded
        return report
    }

    private func record(report: inout DrainReport, since t0: UInt64) {
        let dt = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e9
        report.milliseconds = dt * 1000
        if report.batches > 0 {
            merge.ticks += 1
            merge.batches += report.batches
            merge.entries += report.entries
            merge.seconds += dt
            merge.longestTickMs = max(merge.longestTickMs, dt * 1000)
        }
    }

    /// Merges one batch on the main actor. Returns the entries appended.
    private func mergeBatch(_ b: DirBatch) -> Int {
        guard b.generation == engine.generation, let dir = pendingTokens.removeValue(forKey: b.token) else { return 0 }
        switch b.outcome {
        case .listed:
            listed += 1
            mounts += b.mountPoints
            cloudOnly += b.cloudOnlyFolders
            approximate += b.approximate
            changed += b.droppedEntries
            return tree.mergeListing(dir: dir, batch: b) { token, id in pendingTokens[token] = id }
        case .inaccessible(let e):
            switch e {
            case EPERM: privacy += 1
            case EACCES: permissions += 1
            default: otherInaccessible += 1
            }
            tree.mergeLeaf(dir: dir, extra: .inaccessible, errno: e)
        case .cloudOnly:
            cloudOnly += 1
            tree.mergeLeaf(dir: dir, extra: .dataless)
        case .otherVolume:
            mounts += 1
            tree.mergeLeaf(dir: dir, extra: .mountPoint)
        case .vanished:
            changed += 1
            if dir == 0 { tree.mergeLeaf(dir: 0, extra: .inaccessible, errno: ENOENT) } else { tree.mergeVanished(dir: dir) }
        }
        return 0
    }

    // MARK: Ending

    /// Stops the scan (P1-08): workers stop between directories, completed batches already
    /// queued are merged, unlisted folders are flagged incomplete. Returns within about
    /// 200 ms; a worker stuck in a system call is abandoned (P1-34). Call `finalize()` next.
    public func stop() {
        guard phase == .scanning else { return }
        finish(.stopped)
    }

    private func finish(_ reason: ScanEndReason) {
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        engine.requestEnd(reason)
        // Completed listings already in the queue are kept (bounded by the queue size).
        var report = DrainReport()
        while let b = engine.handoff.pop() {
            report.batches += 1
            report.entries += mergeBatch(b)
        }
        engine.handoff.removeAll()
        record(report: &report, since: t0)
        merge.blockedPushes = engine.handoff.blockedPushes
        if !pendingTokens.isEmpty {
            let left = pendingTokens.values.sorted()
            incomplete = left.count
            tree.markIncomplete(left)
            pendingTokens.removeAll()
        }
        let effective: ScanEndReason = reason == .completed && incomplete > 0 ? .stopped : reason
        // Workers check cancellation between directories and between listing calls; give them
        // a moment so no descriptor outlives the scan, then abandon any that are stuck.
        let elapsed = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e9
        if !engine.waitForWorkers(timeout: max(0.15 - elapsed, 0.01)) {
            abandoned = engine.liveWorkers.load(ordering: .acquiring)
        }
        engine.closeRoot()
        scanSeconds = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - engine.startTime) / 1e9
        phase = .ended(effective)
    }

    // MARK: Finalize

    /// Finalize for complete and partial scans (P2-09): hard link owners, `sizeOrder`,
    /// `ExtensionStats`, palette. Ends the power activity.
    @discardableResult
    public func finalize() -> ScanResult {
        guard case .ended(let reason) = phase else {
            if let r = result { return r }
            preconditionFailure("finalize() before the scan ended")
        }
        let timings = tree.finalize()
        activity.end()
        let r = ScanResult(
            root: root, endReason: reason, isComplete: tree.isScanComplete,
            totalAllocated: tree.size[0], totalLogical: tree.logicalSize[0], itemCount: Int(tree.itemCount[0]),
            nodes: tree.count, directoriesListed: listed,
            inaccessiblePrivacy: privacy, inaccessiblePermissions: permissions, inaccessibleOther: otherInaccessible,
            changedDuringScan: changed, cloudOnlyFolders: cloudOnly, otherVolumes: mounts,
            sizesApproximate: approximate > 0, approximateFiles: approximate, incompleteFolders: incomplete,
            hardLinkGroups: tree.hardLinks.count, hardLinkGroupsWithUnseenLinks: tree.hardLinks.groupsWithUnseenLinks,
            scanSeconds: scanSeconds, finalize: timings, merge: merge, abandonedWorkers: abandoned)
        result = r
        phase = .finalized(reason)
        return r
    }

    // MARK: Progress

    /// Live counters plus the current path (P1-07). Cheap; safe to call on every timer tick.
    public var progress: ScanProgress {
        let c = engine.counters
        var p = ScanProgress()
        p.items = c.items.load(ordering: .relaxed)
        p.bytes = UInt64(max(c.bytes.load(ordering: .relaxed), 0))
        p.directories = c.directories.load(ordering: .relaxed)
        p.inaccessiblePrivacy = c.privacy.load(ordering: .relaxed)
        p.inaccessiblePermissions = c.permissions.load(ordering: .relaxed)
        p.inaccessibleOther = c.otherErrors.load(ordering: .relaxed)
        p.changedDuringScan = c.changed.load(ordering: .relaxed)
        p.cloudOnlyFolders = c.cloudOnly.load(ordering: .relaxed)
        p.otherVolumes = c.otherVolumes.load(ordering: .relaxed)
        p.approximateSizes = c.approximate.load(ordering: .relaxed)
        p.currentPath = engine.currentPath
        p.nodesMerged = tree.count
        p.queuedBatches = engine.handoff.backlog.batches
        p.elapsed = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - engine.startTime) / 1e9
        return p
    }

    /// True while the power activity is held (scan start through finalize).
    public var holdsActivity: Bool { activity.isActive }

    /// Scan generation token of this session's engine.
    public var generation: UInt64 { engine.generation }
}

/// Holds the scan's `ProcessInfo` activity (P1-12) so it can also be ended from `deinit`.
final class ActivityHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    var isActive: Bool { lock.withLock { token != nil } }

    func begin(reason: String) {
        lock.withLock {
            guard token == nil else { return }
            token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        }
    }

    func end() {
        lock.withLock {
            if let t = token { ProcessInfo.processInfo.endActivity(t) }
            token = nil
        }
    }
}
