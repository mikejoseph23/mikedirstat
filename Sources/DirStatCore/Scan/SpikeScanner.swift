// Milestone 2 spike: parallel driver for scanner A (getattrlistbulk) and scanner B
// (FileManager). One directory per unit of work. Throwaway quality.

import Darwin
import Foundation

/// Turn dataless materialization off (or back to default) for the calling thread.
@discardableResult
public func spikeSetMaterialize(off: Bool, scope: Int32 = 1 /* IOPOL_SCOPE_THREAD */) -> Int32 {
    // IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES = 3; OFF = 1, DEFAULT = 0
    setiopolicy_np(3, scope, off ? 1 : 0)
}

public func spikeGetMaterialize(scope: Int32 = 1) -> Int32 {
    getiopolicy_np(3, scope)
}

public func spikeNow() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// Shared LIFO work queue of directory paths. `outstanding` counts directories queued or
/// being listed; the scan ends when it reaches zero.
final class SpikeWorkQueue: @unchecked Sendable {
    private let cond = NSCondition()
    private var stack: [String] = []
    private var outstanding = 0
    private var waiting = 0

    func push(_ items: [String]) {
        guard !items.isEmpty else { return }
        cond.lock()
        stack.append(contentsOf: items)
        outstanding += items.count
        // Wake only as many sleepers as there are new items (no thundering herd).
        for _ in 0..<min(items.count, waiting) { cond.signal() }
        cond.unlock()
    }

    /// Blocking pop for dedicated threads. nil means the scan is finished.
    func pop() -> String? {
        cond.lock()
        defer { cond.unlock() }
        while stack.isEmpty && outstanding > 0 {
            waiting += 1
            cond.wait()
            waiting -= 1
        }
        return stack.popLast()
    }

    enum TryPop { case item(String), wait, finished }

    /// Non-blocking pop for the cooperative pool.
    func tryPop() -> TryPop {
        cond.lock()
        defer { cond.unlock() }
        if let p = stack.popLast() { return .item(p) }
        return outstanding > 0 ? .wait : .finished
    }

    func done() {
        cond.lock()
        outstanding -= 1
        if outstanding == 0 { cond.broadcast() }
        cond.unlock()
    }
}

struct SpikeContext: Sendable {
    var root: String
    var rootDev: Int32
    var options: SpikeScanOptions
    var request: BulkRequest
}

public let spikeFMKeys: [URLResourceKey] = [
    .nameKey, .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isVolumeKey,
    .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .totalFileSizeKey, .fileSizeKey,
    .linkCountKey, .fileResourceIdentifierKey, .contentModificationDateKey, .mayShareFileContentKey,
]

public func spikePOSIXErrno(_ error: Error) -> Int32 {
    let ns = error as NSError
    if ns.domain == NSPOSIXErrorDomain { return Int32(ns.code) }
    if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
        if u.domain == NSPOSIXErrorDomain { return Int32(u.code) }
        return spikePOSIXErrno(u)
    }
    return -Int32(ns.code)   // negative: Cocoa code with no POSIX errno underneath
}

/// One worker's state: its accumulator plus an engine-specific lister.
final class SpikeWorker: @unchecked Sendable {
    let acc = SpikeAccumulator()
    let ctx: SpikeContext
    let bulk: BulkLister?

    init(ctx: SpikeContext) {
        self.ctx = ctx
        bulk = ctx.options.engine == .bulk ? BulkLister(request: ctx.request) : nil
    }

    /// Lists one directory and returns the subdirectories to descend into.
    func listDirectory(_ path: String) -> [String] {
        let t0 = spikeNow()
        let out: [String]
        switch ctx.options.engine {
        case .bulk: out = listBulk(path)
        case .fm, .fmenum: out = listFM(path)
        }
        let dt = spikeNow() - t0
        if dt > 0.05 { acc.slowDirs.append((dt, path)) }
        return out
    }

    private func listBulk(_ path: String) -> [String] {
        let (fd, err) = spikeOpenDir(path)
        if fd < 0 { acc.errors.append((path, err)); return [] }
        defer { close(fd) }
        if !ctx.options.crossMounts && path != ctx.root {
            var st = stat()
            if fstat(fd, &st) == 0 && st.st_dev != ctx.rootDev {
                acc.mountPoints.append((path, "devid"))
                return []
            }
        }
        var subdirs: [String] = []
        let collect = ctx.options.collect
        let crossMounts = ctx.options.crossMounts
        let lerr = bulk!.list(fd: fd) { e, name in
            acc.nameBytes += name.count
            let mayShare = e.hasExtFlags && e.extFlags & 0x1 != 0
            if collect || e.type == .dir || e.linkCount > 1 || mayShare || e.error != 0 || e.isFirmlink {
                let s = String(decoding: name, as: UTF8.self)
                e.path = path == "/" ? "/" + s : path + "/" + s
            }
            if e.error != 0 { acc.errors.append((e.path, e.error)) }
            if e.type == .dir {
                if e.mountStatus & BulkAttr.mntPoint != 0 && !crossMounts {
                    e.isMountPoint = true
                    acc.mountPoints.append((e.path, "mntstatus"))
                } else if e.isDataless {
                    // Cloud-only folder: never listed.
                } else {
                    subdirs.append(e.path)
                }
            }
            acc.add(e, collect: collect)
        }
        if lerr != 0 { acc.errors.append((path, lerr)) }
        return subdirs
    }

    private func listFM(_ path: String) -> [String] {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: spikeFMKeys, options: [])
        } catch {
            acc.errors.append((path, spikePOSIXErrno(error)))
            return []
        }
        var subdirs: [String] = []
        let keySet = Set(spikeFMKeys)
        for u in urls {
            var e = SpikeEntry()
            e.path = u.path
            guard let v = try? u.resourceValues(forKeys: keySet) else {
                e.error = -1
                acc.errors.append((e.path, -1))
                acc.add(e, collect: ctx.options.collect)
                continue
            }
            fillFM(&e, v)
            if e.type == .dir {
                if v.isVolume == true && !ctx.options.crossMounts {
                    e.isMountPoint = true
                    acc.mountPoints.append((e.path, "isVolumeKey"))
                } else {
                    subdirs.append(e.path)
                }
            }
            acc.nameBytes += (v.name ?? "").utf8.count
            acc.add(e, collect: ctx.options.collect)
        }
        return subdirs
    }
}

func fillFM(_ e: inout SpikeEntry, _ v: URLResourceValues) {
    if v.isSymbolicLink == true { e.type = .symlink }
    else if v.isDirectory == true { e.type = .dir }
    else if v.isRegularFile == true { e.type = .file }
    else { e.type = .other }
    e.allocSize = Int64(v.totalFileAllocatedSize ?? -1)
    e.dataAlloc = Int64(v.fileAllocatedSize ?? -1)
    e.logicalSize = Int64(v.totalFileSize ?? -1)
    e.linkCount = UInt32(v.linkCount ?? 0)
    e.modSec = Int64(v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    e.mayShare = v.mayShareFileContent
    if let rid = v.fileResourceIdentifier {
        e.resourceID = String(describing: rid)
        // NSData of (dev, ino) in practice; hash it into fileID so dedupe can use it.
        e.fileID = UInt64(bitPattern: Int64((rid as? NSObject)?.hash ?? 0))
    }
}

public enum SpikeScanner {
    public static func rootDevice(_ root: String, realDev: Bool) -> Int32 {
        var st = stat()
        return lstat(root, &st) == 0 ? st.st_dev : 0
    }

    /// Scan `root` with dedicated threads (the hypothesis) or the cooperative pool.
    public static func scan(root: String, options: SpikeScanOptions) async -> SpikeScanResult {
        let ctx = SpikeContext(root: root, rootDev: rootDevice(root, realDev: options.realDev), options: options,
                               request: BulkRequest.forSet(options.attrs, realDev: options.realDev))
        if options.engine == .fmenum { return scanFMEnumerator(ctx) }
        switch options.pool {
        case .threads: return scanThreads(ctx)
        case .tasks: return await scanTasks(ctx)
        }
    }

    public static func scanBlocking(root: String, options: SpikeScanOptions) -> SpikeScanResult {
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await scan(root: root, options: options)
            sem.signal()
        }
        sem.wait()
        return box.value!
    }

    final class ResultBox: @unchecked Sendable { var value: SpikeScanResult? }

    static func scanThreads(_ ctx: SpikeContext) -> SpikeScanResult {
        let q = SpikeWorkQueue()
        let workers = (0..<max(ctx.options.workers, 1)).map { _ in SpikeWorker(ctx: ctx) }
        let group = DispatchGroup()
        let t0 = spikeNow()
        q.push([ctx.root])
        for w in workers {
            group.enter()
            let t = Thread {
                if ctx.options.materializeOff { spikeSetMaterialize(off: true) }
                while let dir = q.pop() {
                    q.push(w.listDirectory(dir))
                    q.done()
                }
                group.leave()
            }
            t.stackSize = 1 << 20
            t.start()
        }
        group.wait()
        let wall = spikeNow() - t0
        return spikeFinalize(workers.map(\.acc), options: ctx.options, root: ctx.root, wall: wall)
    }

    static func scanTasks(_ ctx: SpikeContext) async -> SpikeScanResult {
        let q = SpikeWorkQueue()
        let workers = (0..<max(ctx.options.workers, 1)).map { _ in SpikeWorker(ctx: ctx) }
        let t0 = spikeNow()
        q.push([ctx.root])
        await withTaskGroup(of: Void.self) { group in
            for w in workers {
                group.addTask {
                    while true {
                        switch q.tryPop() {
                        case .item(let dir):
                            // Thread-scoped policy: set on whatever pool thread runs this
                            // directory; there is no suspension point until the listing ends.
                            if ctx.options.materializeOff { spikeSetMaterialize(off: true) }
                            q.push(w.listDirectory(dir))
                            q.done()
                        case .wait:
                            // Cannot block a cooperative thread on the condition: poll.
                            try? await Task.sleep(nanoseconds: 200_000)
                        case .finished:
                            return
                        }
                    }
                }
            }
        }
        let wall = spikeNow() - t0
        return spikeFinalize(workers.map(\.acc), options: ctx.options, root: ctx.root, wall: wall)
    }

    /// Scanner B, single-threaded, using the deep FileManager enumerator.
    static func scanFMEnumerator(_ ctx: SpikeContext) -> SpikeScanResult {
        if ctx.options.materializeOff { spikeSetMaterialize(off: true) }
        let acc = SpikeAccumulator()
        let t0 = spikeNow()
        let keySet = Set(spikeFMKeys)
        let errs = ErrorBox()
        let en = FileManager.default.enumerator(
            at: URL(fileURLWithPath: ctx.root, isDirectory: true), includingPropertiesForKeys: spikeFMKeys, options: [],
            errorHandler: { url, error in
                errs.items.append((url.path, spikePOSIXErrno(error)))
                return true
            })
        while let u = en?.nextObject() as? URL {
            var e = SpikeEntry()
            e.path = u.path
            guard let v = try? u.resourceValues(forKeys: keySet) else { acc.errors.append((e.path, -1)); continue }
            fillFM(&e, v)
            if e.type == .dir && v.isVolume == true && !ctx.options.crossMounts {
                e.isMountPoint = true
                acc.mountPoints.append((e.path, "isVolumeKey"))
                en?.skipDescendants()
            }
            acc.add(e, collect: ctx.options.collect)
        }
        acc.errors += errs.items
        return spikeFinalize([acc], options: ctx.options, root: ctx.root, wall: spikeNow() - t0)
    }

    final class ErrorBox: @unchecked Sendable { var items: [(path: String, errno: Int32)] = [] }
}
