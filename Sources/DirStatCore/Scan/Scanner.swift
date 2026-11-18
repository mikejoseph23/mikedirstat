import Darwin
import Foundation
import Synchronization

/// Scan generations: every engine gets a fresh one, and batches carry it, so a late result
/// from an abandoned worker can never land in another scan (P1-34).
private let scanGenerations = Atomic<UInt64>(0)

/// Per-worker "current path" slot, so workers never contend on one lock.
final class WorkerSlot: Sendable {
    let path = Mutex<String>("")
    let stamp = Atomic<UInt64>(0)
}

/// The parallel scanner (architecture decisions, "Concurrency"): a bounded pool of dedicated
/// threads, min(8, performance cores) and at least 2, one directory per unit of work. Each
/// worker lists with its own buffer and hands each completed directory to the main actor as
/// one batch on a bounded queue. Swift concurrency is not used here. A new scan always gets a
/// new engine, so a fresh pool; a stuck worker of an old engine is abandoned and its thread
/// exits when its system call returns.
final class ScanEngine: @unchecked Sendable {
    let generation: UInt64
    let root: ScanRoot
    let rootFD: Int32
    let options: ScanOptions
    let extensions: ExtensionTable
    let work = WorkStack()
    let handoff: HandoffQueue
    let counters = ScanCounters()
    let slots: [WorkerSlot]
    private let cancelledFlag = Atomic<Bool>(false)
    private let requestedEnd = Mutex<ScanEndReason?>(nil)
    private let nextToken = Atomic<UInt64>(1)
    let liveWorkers = Atomic<Int>(0)
    private let consecutiveFailures = Atomic<Int>(0)
    private let rootClosed = Atomic<Bool>(false)
    private let watcher = Mutex<DispatchSourceFileSystemObject?>(nil)
    private let watcherDone = DispatchSemaphore(value: 0)
    let startTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

    init(root: ScanRoot, rootFD: Int32, options: ScanOptions, extensions: ExtensionTable) {
        generation = scanGenerations.wrappingAdd(1, ordering: .relaxed).newValue
        self.root = root
        self.rootFD = rootFD
        self.options = options
        self.extensions = extensions
        handoff = HandoffQueue(maxCost: options.queueCapacityEntries, maxBatches: options.queueCapacityBatches)
        slots = (0 ..< max(options.workerCount, 1)).map { _ in WorkerSlot() }
    }

    var isCancelled: Bool { cancelledFlag.load(ordering: .relaxed) }
    var endRequest: ScanEndReason? { requestedEnd.withLock { $0 } }

    // MARK: Lifecycle

    func start() {
        startWatcher()
        work.push([WorkItem(token: 0, path: [], isFirmlink: false)])
        for slot in slots {
            liveWorkers.wrappingAdd(1, ordering: .relaxed)
            let t = Thread { [self] in
                self.workerMain(slot)
                self.liveWorkers.wrappingSubtract(1, ordering: .acquiringAndReleasing)
            }
            t.name = "mds.scanner"
            t.stackSize = 1 << 20
            t.qualityOfService = .userInitiated
            t.start()
        }
    }

    /// Ends the scan early (or acknowledges completion). Idempotent; the first reason wins.
    func requestEnd(_ reason: ScanEndReason) {
        let first = requestedEnd.withLock { r -> Bool in
            if r != nil { return false }
            r = reason
            return true
        }
        guard first else { return }
        cancelledFlag.store(true, ordering: .releasing)
        work.cancel()
        handoff.cancel()
    }

    /// Waits up to `timeout` seconds for every worker to exit. Returns false if some worker
    /// is still inside a system call (it is abandoned).
    func waitForWorkers(timeout: Double) -> Bool {
        let deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(timeout * 1e9)
        while liveWorkers.load(ordering: .acquiring) > 0 {
            if clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline { return false }
            usleep(500)
        }
        return true
    }

    var workersFinished: Bool { liveWorkers.load(ordering: .acquiring) == 0 }

    /// Closes the root descriptor (after stopping the watcher that shares it). Idempotent.
    func closeRoot() {
        guard !rootClosed.exchange(true, ordering: .acquiringAndReleasing) else { return }
        if let w = watcher.withLock({ $0 }) {
            w.cancel()
            _ = watcherDone.wait(timeout: .now() + 0.1)
        } else {
            close(rootFD)
        }
    }

    /// Unmount (revoke), deletion or a move of the root ends the scan (P1-41).
    private func startWatcher() {
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: rootFD, eventMask: [.delete, .rename, .revoke], queue: DispatchQueue.global(qos: .utility))
        let fd = rootFD
        let done = watcherDone
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let ev = src.data
            self.requestEnd(ev.contains(.revoke) ? .volumeDisconnected : .rootVanished)
        }
        src.setCancelHandler {
            close(fd)
            done.signal()
        }
        watcher.withLock { $0 = src }
        src.resume()
    }

    // MARK: Workers

    private func workerMain(_ slot: WorkerSlot) {
        // Never materialize dataless files from this thread (P1-46). Overrides a process-wide ON.
        // IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES = 3, IOPOL_SCOPE_THREAD = 1, IOPOL_MATERIALIZE_DATALESS_FILES_OFF = 1.
        _ = setiopolicy_np(3, 1, 1)
        let lister = DirectoryLister()
        var extCache: [String: UInt16] = [:]
        while let item = work.pop() {
            if isCancelled { work.done(); break }
            var subdirs: [WorkItem] = []
            let batch = listOne(item, lister: lister, extCache: &extCache, slot: slot, subdirs: &subdirs)
            // A late result after Stop or abandonment is dropped here (generation check is in the merge).
            if isCancelled { work.done(); break }
            if handoff.push(batch) { work.push(subdirs) }
            work.done()
        }
    }

    @inline(__always) private func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private func outcome(forOpenErrno e: Int32) -> BatchOutcome {
        switch e {
        case ENOENT, ENOTDIR, ELOOP:
            counters.changed.wrappingAdd(1, ordering: .relaxed)
            noteFailure()
            return .vanished
        case EDEADLK:
            counters.cloudOnly.wrappingAdd(1, ordering: .relaxed)
            return .cloudOnly
        case EPERM:
            counters.privacy.wrappingAdd(1, ordering: .relaxed)
            return .inaccessible(e)
        case EACCES:
            counters.permissions.wrappingAdd(1, ordering: .relaxed)
            return .inaccessible(e)
        default:
            counters.otherErrors.wrappingAdd(1, ordering: .relaxed)
            if e == EIO || e == ENXIO || e == ENODEV || e == EBADF || e == ETIMEDOUT || e == ESTALE { noteFailure() }
            return .inaccessible(e)
        }
    }

    /// A burst of vanished or I/O failures triggers a reachability check of the root (P1-41).
    private func noteFailure() {
        let n = consecutiveFailures.wrappingAdd(1, ordering: .relaxed).newValue
        guard n % 32 == 0 else { return }
        var st = stat()
        if fstat(rootFD, &st) != 0 {
            requestEnd(.volumeDisconnected)
        } else if st.st_nlink == 0 {
            requestEnd(.rootVanished)
        } else {
            var lst = stat()
            if lstat(root.path, &lst) != 0 && errno == ENOENT { requestEnd(.rootVanished) }
            else if lst.st_dev != st.st_dev || lst.st_ino != st.st_ino { requestEnd(.rootVanished) }
        }
    }

    /// Opens a folder relative to the root descriptor without following any symlink in the
    /// path (`O_NOFOLLOW_ANY`, or component by component with `O_NOFOLLOW` beyond `PATH_MAX`).
    private func openRelative(_ path: [UInt8]) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        if path.isEmpty { return openat(rootFD, ".", flags) }
        if path.count < Int(PATH_MAX) - 1 {
            var z = path
            z.append(0)
            return z.withUnsafeBufferPointer { p in
                p.baseAddress!.withMemoryRebound(to: CChar.self, capacity: z.count) { openat(rootFD, $0, flags | O_NOFOLLOW_ANY) }
            }
        }
        var fd = rootFD
        for comp in path.split(separator: 0x2F, omittingEmptySubsequences: true) {
            var z = Array(comp)
            z.append(0)
            let next = z.withUnsafeBufferPointer { p in
                p.baseAddress!.withMemoryRebound(to: CChar.self, capacity: z.count) { openat(fd, $0, flags | O_NOFOLLOW) }
            }
            let err = errno
            if fd != rootFD { close(fd) }
            if next < 0 { errno = err; return -1 }
            fd = next
        }
        return fd
    }

    private func listOne(_ item: WorkItem, lister: DirectoryLister, extCache: inout [String: UInt16],
                         slot: WorkerSlot, subdirs: inout [WorkItem]) -> DirBatch {
        var batch = DirBatch(generation: generation, token: item.token, outcome: .listed)
        let t = now()
        if t &- slot.stamp.load(ordering: .relaxed) > 20_000_000 {
            slot.stamp.store(t, ordering: .relaxed)
            let rel = String(decoding: item.path, as: UTF8.self)
            slot.path.withLock { $0 = rel }
        }
        if let hook = options.openHook {
            let e = hook(String(decoding: item.path, as: UTF8.self))
            if e != 0 { batch.outcome = outcome(forOpenErrno: e); return batch }
        }
        var fd: Int32 = -1
        var err: Int32 = 0
        for _ in 0 ..< 4 {
            fd = openRelative(item.path)
            if fd >= 0 { break }
            err = errno
            if err != EINTR { break }
        }
        if fd < 0 { batch.outcome = outcome(forOpenErrno: err); return batch }
        defer { close(fd) }

        // Fallback volume check for file systems without mount status (P1-39). With logical
        // device IDs the Data volume firmlinks share the root's device, so they pass anyway.
        if !item.path.isEmpty && !(item.isFirmlink && root.path == "/") {
            var st = stat()
            if fstat(fd, &st) == 0 && st.st_dev != root.device {
                counters.otherVolumes.wrappingAdd(1, ordering: .relaxed)
                batch.outcome = .otherVolume
                return batch
            }
        }

        var bytes: UInt64 = 0
        let blockSize = max(root.blockSize, 1)
        let ignoreAlloc = options.ignoreAllocatedSize
        var lerr = lister.list(fd: fd, isCancelled: { self.isCancelled }) { e, name in
            if e.error != 0 {
                counters.entryErrors.wrappingAdd(1, ordering: .relaxed)
                if e.error == ENOENT || !e.hasType { batch.droppedEntries += 1; return }
            }
            guard name.count > 0 else { batch.droppedEntries += 1; return }
            let len = min(name.count, 255)
            let nameStart = UInt32(batch.names.count)
            batch.names.append(contentsOf: UnsafeRawBufferPointer(rebasing: name[0 ..< len]))
            var flags: UInt16 = 0
            var alloc: UInt64 = 0
            var logical: UInt64 = 0
            var ext: UInt16 = 0
            var token: UInt64 = 0
            switch e.objType {
            case Attr.vdir:
                flags = NodeFlags.directory.rawValue
                if e.mountStatus & (Attr.mntPoint | Attr.mntTrigger) != 0 {
                    flags |= NodeFlags.mountPoint.rawValue | NodeFlags.listed.rawValue | NodeFlags.complete.rawValue
                    batch.mountPoints += 1
                } else if e.flags & Attr.sfDataless != 0 {
                    flags |= NodeFlags.dataless.rawValue | NodeFlags.listed.rawValue | NodeFlags.complete.rawValue
                    batch.cloudOnlyFolders += 1
                } else {
                    token = nextToken.wrappingAdd(1, ordering: .relaxed).newValue
                    var child = item.path
                    if !child.isEmpty { child.append(0x2F) }
                    child.append(contentsOf: UnsafeRawBufferPointer(rebasing: name[0 ..< len]))
                    subdirs.append(WorkItem(token: token, path: child, isFirmlink: e.flags & Attr.sfFirmlink != 0))
                }
                if Packages.isPackageName(UnsafeRawBufferPointer(rebasing: name[0 ..< len])) { flags |= NodeFlags.package.rawValue }
            case Attr.vreg, Attr.vlnk:
                flags = e.objType == Attr.vreg ? 0 : NodeFlags.symlink.rawValue
                logical = e.hasLogical ? UInt64(max(e.logical, 0)) : 0
                if e.hasAlloc && !ignoreAlloc {
                    alloc = UInt64(max(e.alloc, 0))
                } else {
                    // P1-38: logical size rounded up to the volume block size.
                    alloc = (logical + blockSize - 1) / blockSize * blockSize
                    flags |= NodeFlags.sizeApproximate.rawValue
                    batch.approximate += 1
                }
                if e.flags & Attr.sfDataless != 0 { flags |= NodeFlags.dataless.rawValue }
                if e.objType == Attr.vreg {
                    if e.hasExtFlags && e.extFlags & (Attr.efMayShareBlocks | Attr.efSharesAllBlocks) != 0 {
                        flags |= NodeFlags.clone.rawValue
                    }
                    if e.linkCount > 1 && e.hasFileID {
                        flags |= NodeFlags.hardLink.rawValue
                        batch.links.append(BatchLink(entry: UInt32(batch.entries.count), linkCount: e.linkCount,
                                                     device: e.devID, fileID: e.fileID))
                    }
                    if let x = ExtensionRule.extensionOf(nameBytes: UnsafeRawBufferPointer(rebasing: name[0 ..< len])) {
                        if let id = extCache[x] { ext = id } else {
                            ext = extensions.intern(x)
                            extCache[x] = ext
                        }
                    }
                }
                bytes &+= alloc
            default:
                flags = NodeFlags.special.rawValue
                logical = e.hasLogical ? UInt64(max(e.logical, 0)) : 0
                alloc = e.hasAlloc ? UInt64(max(e.alloc, 0)) : 0
                bytes &+= alloc
            }
            let mtime = UInt32(clamping: max(e.modSec, 0))
            batch.entries.append(BatchEntry(nameStart: nameStart, nameLength: UInt16(len), flags: flags, ext: ext,
                                            mtime: mtime, allocated: alloc, logical: logical, token: token))
        }
        if lerr == 0, let hook = options.listHook {
            lerr = hook(String(decoding: item.path, as: UTF8.self))
        }
        switch lerr {
        case 0:
            break
        case DirectoryLister.cancelledResult:
            // Half-read listing: discarded; the folder is flagged incomplete at the end.
            subdirs.removeAll()
            return batch
        default:
            subdirs.removeAll()
            // A listing that fails part way is discarded whole: never a folder with only some children.
            return DirBatch(generation: generation, token: item.token, outcome: outcome(forOpenErrno: lerr))
        }
        consecutiveFailures.store(0, ordering: .relaxed)
        counters.items.wrappingAdd(batch.entries.count, ordering: .relaxed)
        counters.bytes.wrappingAdd(Int(truncatingIfNeeded: bytes), ordering: .relaxed)
        counters.directories.wrappingAdd(1, ordering: .relaxed)
        if batch.approximate > 0 { counters.approximate.wrappingAdd(batch.approximate, ordering: .relaxed) }
        if batch.mountPoints > 0 { counters.otherVolumes.wrappingAdd(batch.mountPoints, ordering: .relaxed) }
        if batch.cloudOnlyFolders > 0 { counters.cloudOnly.wrappingAdd(batch.cloudOnlyFolders, ordering: .relaxed) }
        if batch.droppedEntries > 0 { counters.changed.wrappingAdd(batch.droppedEntries, ordering: .relaxed) }
        return batch
    }

    /// The most recently updated worker path, joined to the root.
    var currentPath: String {
        var best: (UInt64, String) = (0, "")
        for s in slots {
            let st = s.stamp.load(ordering: .relaxed)
            if st > best.0 { best = (st, s.path.withLock { $0 }) }
        }
        if best.1.isEmpty { return root.path }
        return root.path == "/" ? "/" + best.1 : root.path + "/" + best.1
    }
}
