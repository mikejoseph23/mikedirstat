import ArgumentParser
import DirStatCore
import Foundation

extension MDS {
    /// `mds scan <path>` runs the production scanner (default `run` subcommand). The other
    /// subcommands are the Milestone 2 spike's prototype scanners and probes.
    struct Scan: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "scan",
            abstract: "Scan a directory tree with the production scanner; spike engines and probes as subcommands.",
            subcommands: [ScanRun.self, ScanSpike.self, ScanCompare.self, ScanBench.self, ScanProbe.self, ScanErrno.self,
                          ScanDataless.self, ScanNoMaterialize.self, ScanMounts.self, ScanFallback.self],
            defaultSubcommand: ScanRun.self
        )
    }
}

struct EngineOptions: ParsableArguments {
    @Option(help: "Engine: bulk (getattrlistbulk), fm (FileManager per directory), fmenum (FileManager deep enumerator).")
    var engine: String = "bulk"
    @Option(help: "Worker count.")
    var workers: Int = 1
    @Option(help: "Worker pool: threads (dedicated) or tasks (cooperative pool).")
    var pool: String = "threads"
    @Option(help: "Bulk attribute set: minimal, clone, full.")
    var attrs: String = "clone"
    @Flag(help: "Do not turn dataless materialization off (DANGER: may download cloud files).")
    var allowMaterialize = false
    @Flag(help: "Descend into other mounted volumes.")
    var crossMounts = false
    @Flag(help: "Pass FSOPT_RETURN_REALDEV.")
    var realdev = false

    func options(collect: Bool = false) throws -> SpikeScanOptions {
        var o = SpikeScanOptions()
        guard let e = SpikeEngine(rawValue: engine) else { throw ValidationError("bad --engine") }
        guard let p = SpikePool(rawValue: pool) else { throw ValidationError("bad --pool") }
        guard let a = SpikeAttrSet(rawValue: attrs) else { throw ValidationError("bad --attrs") }
        o.engine = e; o.pool = p; o.attrs = a
        o.workers = workers
        o.collect = collect
        o.materializeOff = !allowMaterialize
        o.crossMounts = crossMounts
        o.realDev = realdev
        return o
    }
}

func fmtBytes(_ b: Int64) -> String {
    let kb = Double(b) / 1024
    if kb < 1024 { return String(format: "%.0f KiB", kb) }
    if kb < 1024 * 1024 { return String(format: "%.1f MiB", kb / 1024) }
    return String(format: "%.2f GiB", kb / 1024 / 1024)
}

func errnoName(_ e: Int32) -> String {
    switch e {
    case EPERM: return "EPERM"
    case EACCES: return "EACCES"
    case ENOENT: return "ENOENT"
    case ENOTDIR: return "ENOTDIR"
    case ELOOP: return "ELOOP"
    case ENAMETOOLONG: return "ENAMETOOLONG"
    case EDEADLK: return "EDEADLK"
    case EAGAIN: return "EAGAIN"
    case EIO: return "EIO"
    case EINVAL: return "EINVAL"
    case ETIMEDOUT: return "ETIMEDOUT"
    case ENOTSUP: return "ENOTSUP"
    case -1: return "resourceValues failed"
    default: return e < 0 ? "Cocoa \(-e)" : "errno \(e)"
    }
}

func printSummary(_ r: SpikeScanResult) {
    let o = r.options
    print("root: \(r.root)  engine: \(o.engine.rawValue)  pool: \(o.pool.rawValue)  workers: \(o.workers)  attrs: \(o.attrs.rawValue)")
    print(String(format: "wall: %.3f s  entries: %d  (%.0f entries/s)", r.wallSeconds, r.entries, r.entriesPerSecond))
    print("dirs: \(r.dirs)  files: \(r.files)  symlinks: \(r.symlinks)  other: \(r.others)")
    print("alloc raw: \(r.allocRaw / 1024) KiB (\(fmtBytes(r.allocRaw)))")
    print("alloc hard-link deduped: \(r.allocHardlinkDeduped / 1024) KiB (\(fmtBytes(r.allocHardlinkDeduped)))")
    print("alloc clone-aware: \(r.allocCloneAware / 1024) KiB (\(fmtBytes(r.allocCloneAware)))")
    print("alloc clone-aware (partials at private size): \(r.allocCloneAwarePrivate / 1024) KiB (\(fmtBytes(r.allocCloneAwarePrivate)))")
    print("private size, all files: \(r.privateAll / 1024) KiB; non-clone single-link files with private < alloc: \(r.privateLessNoShare) (\(fmtBytes(r.privateLessNoShareBytes)) not private)")
    print("logical: \(r.logicalRaw / 1024) KiB  missing alloc: \(r.missingAlloc)")
    print("hard link groups: \(r.hardLinkGroups) (paths \(r.hardLinkPaths), with unseen links \(r.hardLinkGroupsWithUnseenLinks))")
    print("may-share files: \(r.mayShare)  clone families: \(r.cloneFamilies)  zero clone IDs: \(r.cloneZeroIDs)  compressed: \(r.compressed)")
    print("dataless files: \(r.datalessFiles)  dataless dirs: \(r.datalessDirs.count)")
    var byErr: [Int32: Int] = [:]
    for e in r.errors { byErr[e.errno, default: 0] += 1 }
    print("errors: \(r.errors.count) " + byErr.sorted { $0.key < $1.key }.map { "\(errnoName($0.key))=\($0.value)" }.joined(separator: " "))
    print("mount points skipped: \(r.mountPoints.count)  firmlinks seen: \(r.firmlinks.count)")
}

extension MDS.Scan {
    struct ScanSpike: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "spike", abstract: "Scan one root with a prototype (M2 spike) engine.")
        @Argument var path: String
        @OptionGroup var eng: EngineOptions
        @Flag(help: "Print every entry.") var dump = false
        @Flag(help: "List errors, mount points, firmlinks, dataless dirs.") var details = false
        @Option(help: "Repeat the scan N times (prints each).") var repeats: Int = 1

        func run() throws {
            let opts = try eng.options(collect: dump)
            for _ in 0..<max(repeats, 1) {
                let r = SpikeScanner.scanBlocking(root: path, options: opts)
                printSummary(r)
                if details {
                    for e in r.errors.prefix(50) { print("  error \(errnoName(e.errno)): \(e.path)") }
                    for m in r.mountPoints.prefix(50) { print("  mount (\(m.how)): \(m.path)") }
                    for f in r.firmlinks.prefix(50) { print("  firmlink: \(f)") }
                    for d in r.datalessDirs.prefix(50) { print("  dataless dir: \(d)") }
                    let slow = r.slowDirs.sorted { $0.seconds > $1.seconds }
                    print("  dirs slower than 50 ms: \(slow.count), total \(String(format: "%.1f", slow.reduce(0) { $0 + $1.seconds })) s")
                    for d in slow.prefix(25) { print(String(format: "  slow %.3f s: %@", d.seconds, d.path)) }
                }
                if dump { dumpEntries(r.collected, root: path) }
            }
        }
    }
}

func dumpEntries(_ entries: [SpikeEntry], root: String) {
    print("type alloc logical dataAlloc rsrcLog rsrcAlloc private cloneID refcnt extFlags links fileID linkID dev flags mnt err ret(c/d/f/x) path")
    for e in entries.sorted(by: { $0.path < $1.path }) {
        let rel = e.path.hasPrefix(root) ? String(e.path.dropFirst(root.count)) : e.path
        let r = e.returned
        let ret = String(format: "%08x/%x/%x/%x", r.0, r.1, r.2, r.3)
        let ext = e.hasExtFlags ? String(format: "0x%llx", e.extFlags) : (e.mayShare.map { $0 ? "mayShare" : "noShare" } ?? "-")
        print("\(e.type) \(e.allocSize) \(e.logicalSize) \(e.dataAlloc) \(e.rsrcLogical) \(e.rsrcAlloc) \(e.privateSize) \(e.cloneID) \(e.cloneRefCount) \(ext) \(e.linkCount) \(e.fileID) \(e.linkID) \(e.devID) \(String(format: "0x%x", e.flags)) \(e.mountStatus) \(e.error) \(ret) \(rel.debugDescription)\(e.resourceID.isEmpty ? "" : " rid=" + e.resourceID)")
    }
}
