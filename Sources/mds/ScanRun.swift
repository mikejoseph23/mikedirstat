import ArgumentParser
import Darwin
import DirStatCore
import Foundation

/// Process memory: current and peak physical footprint, in bytes.
func memoryFootprint() -> (current: UInt64, peak: UInt64) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return (0, 0) }
    return (info.phys_footprint, UInt64(max(info.ledger_phys_footprint_peak, 0)))
}

/// Open file descriptors of this process.
func openDescriptorCount() -> Int {
    var n = 0
    for fd in 0 ..< Int32(getdtablesize()) where fcntl(fd, F_GETFD) != -1 { n += 1 }
    return n
}

func human(_ b: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = Double(b)
    var u = 0
    while v >= 1000 && u < units.count - 1 { v /= 1000; u += 1 }
    return u == 0 ? "\(b) B" : String(format: "%.2f %@", v, units[u])
}

extension MDS.Scan {
    struct ScanRun: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Scan one root with the production scanner: totals, top extensions, throughput, finalize time, memory.")

        @Argument(help: "Folder or volume to scan.") var path: String
        @Option(help: "Worker threads (default: min(8, performance cores), at least 2).") var workers: Int?
        @Option(help: "Top extensions to print.") var top: Int = 15
        @Option(help: "Stop the scan after this many seconds (exercises the ended-early path).") var stopAfter: Double?
        @Option(help: "Drain interval in milliseconds (the app's progress timer).") var tick: Double = 10
        @Flag(help: "Check the live roll-up and sizeOrder against a fresh computation.") var verify = false
        @Option(help: ArgumentHelp("Sleep this many ms before opening each folder (testing: stretches a scan).", visibility: .hidden))
        var slowOpenMs: Int = 0
        @Flag(help: "Print inaccessible, mount point and cloud-only folders (first 30 each).") var details = false
        @Flag(help: "Print the root's children by name with allocated KiB and item counts.") var children = false

        func run() throws {
            try MainActor.assumeIsolated { try runScan() }
        }

        @MainActor
        func runScan() throws {
            var options = ScanOptions()
            if let workers { options.workerCount = max(workers, 1) }
            if slowOpenMs > 0 {
                let us = useconds_t(slowOpenMs * 1000)
                options.openHook = { _ in usleep(us); return 0 }
            }
            let session: ScanSession
            do { session = try ScanSession(path: path, options: options) } catch let e as ScanRootError {
                throw ValidationError(e.description)
            }
            let r0 = session.root
            print("root: \(r0.path)\(r0.wasSymlink ? " (resolved from symlink \(r0.requestedPath))" : "")  fs: \(r0.fileSystemType)\(r0.isLocal ? "" : " (network)")  block: \(r0.blockSize)  workers: \(options.workerCount)")
            let fdBase = openDescriptorCount()
            let memBase = memoryFootprint()
            print("baseline footprint: \(human(memBase.current))")
            let t0 = Date()
            session.start()
            var lastPrint = Date()
            while true {
                let rep = session.drain()
                if rep.ended { break }
                if let s = stopAfter, Date().timeIntervalSince(t0) >= s {
                    let ts = Date()
                    session.stop()
                    print(String(format: "stop() returned in %.1f ms", Date().timeIntervalSince(ts) * 1000))
                    break
                }
                if Date().timeIntervalSince(lastPrint) >= 5 {
                    let p = session.progress
                    FileHandle.standardError.write(String(format: "  %.0f s: %d items, %@, %d queued\n", p.elapsed, p.items,
                                                          human(p.bytes), p.queuedBatches).data(using: .utf8)!)
                    lastPrint = Date()
                }
                usleep(useconds_t(tick * 1000))
            }
            print("open descriptors: \(fdBase) before the scan, \(openDescriptorCount()) after it ended")
            let memAtEnd = memoryFootprint()
            let r = session.finalize()
            let mem = memoryFootprint()
            if ProcessInfo.processInfo.environment["MDS_DEBUG"] != nil {
                for (name, b) in session.tree.memoryBreakdown() {
                    print(String(format: "  %@: %.1f MB, %.2f B/node", name, Double(b) / 1e6, Double(b) / Double(session.tree.count)))
                }
            }
            let tree = session.tree
            print("ended: \(r.endReason)  complete: \(r.isComplete)  incomplete folders: \(r.incompleteFolders)  abandoned workers: \(r.abandonedWorkers)")
            print("total: \(human(r.totalAllocated)) allocated (\(r.totalAllocated / 1024) KiB), \(human(r.totalLogical)) logical")
            print("items: \(r.itemCount)  nodes: \(r.nodes)  folders listed: \(r.directoriesListed)")
            print("inaccessible: privacy (EPERM) \(r.inaccessiblePrivacy), permissions (EACCES) \(r.inaccessiblePermissions), other \(r.inaccessibleOther)")
            print("changed during scan: \(r.changedDuringScan)  cloud-only folders: \(r.cloudOnlyFolders)  other volumes: \(r.otherVolumes)  sizes approximate: \(r.sizesApproximate) (\(r.approximateFiles) files)")
            print("hard link groups: \(r.hardLinkGroups) (with unseen links: \(r.hardLinkGroupsWithUnseenLinks))  extensions: \(tree.extensionTable.count - 1)")
            let rate = r.scanSeconds > 0 ? Double(r.itemCount) / r.scanSeconds : 0
            print(String(format: "scan: %.3f s  (%.0f items/s)", r.scanSeconds, rate))
            let m = r.merge
            print(String(format: "merge (main thread): %.3f s total over %d ticks, longest tick %.2f ms, %d batches, peak backlog %d entries, blocked pushes %d",
                         m.seconds, m.ticks, m.longestTickMs, m.batches, m.peakBacklog, m.blockedPushes))
            let f = r.finalize
            print(String(format: "finalize: %.2f ms (hard links %.2f, owners moved %d; sizeOrder %.2f; extension stats %.2f)",
                         f.total, f.hardLinks, f.ownersMoved, f.sizeOrder, f.extensionStats))
            let counted = tree.memoryBreakdown().reduce(0) { $0 + $1.bytes }
            let n = Double(max(tree.count, 1))
            print(String(format: "memory: peak footprint %@ (%.1f B/node), at scan end %@, after finalize %@ (%.1f B/node); store counted %.1f B/node",
                         human(mem.peak), Double(mem.peak) / n, human(memAtEnd.current), human(mem.current), Double(mem.current) / n,
                         Double(counted) / n))
            if let stats = tree.extensionStats {
                print("\ntop extensions by bytes:")
                for e in stats.ranked.prefix(top) {
                    let name = e == 0 ? ExtensionTable.noExtensionName : "." + tree.extensionTable.name(e)
                    print(String(format: "  %-18@ %12@  %9d files  slot %d", name, human(stats.bytes[Int(e)]), stats.files[Int(e)], stats.paletteSlot[Int(e)]))
                }
            }
            if children {
                print("\nchildren of the root (KiB allocated, items, flags):")
                for c in tree.sortedChildren(of: 0, by: ChildSort(.name, ascending: true)) {
                    let f = tree.nodeFlags(c)
                    var tags: [String] = []
                    if f.contains(.directory) { tags.append(tree.directoryState(c).map { "\($0)" } ?? "") }
                    if f.contains(.inaccessible) { tags.append("inaccessible") }
                    if f.contains(.mountPoint) { tags.append("other volume") }
                    if f.contains(.containsIncomplete) { tags.append("contains incomplete") }
                    print(String(format: "  %-14@ %8llu KiB  %5u items  %@", tree.name(c), tree.allocatedSize(c) / 1024, tree.itemCount[Int(c)], tags.joined(separator: ", ")))
                }
            }
            if details { printDetails(tree) }
            if verify { try verifyTree(tree) }
            if let pause = ProcessInfo.processInfo.environment["MDS_PAUSE"], let secs = UInt32(pause) {
                print("PAUSE pid \(getpid())")
                fflush(stdout)
                sleep(secs)
            }
        }

        func printDetails(_ tree: FileTree) {
            var inacc: [String] = [], mounts: [String] = [], cloud: [String] = []
            for i in 0 ..< tree.count {
                let f = tree.nodeFlags(NodeID(i))
                if f.contains(.inaccessible) && inacc.count < 30 { inacc.append("\(tree.inaccessibleCause(NodeID(i))!) \(tree.path(of: NodeID(i)))") }
                if f.contains(.mountPoint) && mounts.count < 30 { mounts.append(tree.path(of: NodeID(i))) }
                if f.contains(.dataless) && f.contains(.directory) && cloud.count < 30 { cloud.append(tree.path(of: NodeID(i))) }
            }
            for s in inacc { print("  inaccessible: \(s)") }
            for s in mounts { print("  other volume: \(s)") }
            for s in cloud { print("  cloud-only folder: \(s)") }
        }

        /// Fresh bottom-up roll-up over visible nodes vs the live totals; sizeOrder vs a sort.
        func verifyTree(_ tree: FileTree) throws {
            let n = tree.count
            var size = [UInt64](repeating: 0, count: n), items = [UInt32](repeating: 0, count: n)
            var visible = [Bool](repeating: true, count: n)
            for i in 0 ..< n {
                visible[i] = !tree.isTombstoned(NodeID(i)) && (i == 0 || visible[Int(tree.parent[i])])
                if !tree.isDirectory(NodeID(i)) { size[i] = tree.size[i] }
            }
            var i = n - 1
            while i > 0 {
                if visible[i] {
                    let p = Int(tree.parent[i])
                    size[p] &+= size[i]
                    items[p] &+= items[i] + 1
                }
                i -= 1
            }
            var bad = 0
            for i in 0 ..< n where visible[i] && tree.isDirectory(NodeID(i)) {
                if size[i] != tree.size[i] || items[i] != tree.itemCount[i] {
                    if bad < 5 { print("  MISMATCH \(tree.path(of: NodeID(i))): live \(tree.size[i])/\(tree.itemCount[i]) fresh \(size[i])/\(items[i])") }
                    bad += 1
                }
            }
            var unsorted = 0
            if let o = tree.sizeOrder {
                for d in 0 ..< n where tree.isDirectory(NodeID(d)) {
                    let kids = o.sortedChildren(of: NodeID(d), in: tree)
                    if Set(kids) != Set(tree.children(NodeID(d)).map { UInt32($0) }) { unsorted += 1; continue }
                    for (a, b) in zip(kids, kids.dropFirst()) where tree.size[Int(a)] < tree.size[Int(b)] && !tree.isTombstoned(a) && !tree.isTombstoned(b) {
                        unsorted += 1
                        break
                    }
                }
            }
            print("verify: \(bad) roll-up mismatches, \(unsorted) unsorted sizeOrder groups")
            if bad > 0 || unsorted > 0 { throw ExitCode(1) }
        }
    }
}
