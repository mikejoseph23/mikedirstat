import ArgumentParser
import Darwin
import DirStatCore
import Foundation

// M2 spike probes: option flags, errno split, dataless behaviour, accuracy and speed tables.

let attrNames: [(group: Int, bit: UInt32, name: String)] = [
    (0, BulkAttr.cmnError, "CMN_ERROR"), (0, BulkAttr.cmnName, "CMN_NAME"), (0, BulkAttr.cmnDevID, "CMN_DEVID"),
    (0, BulkAttr.cmnObjType, "CMN_OBJTYPE"), (0, BulkAttr.cmnModTime, "CMN_MODTIME"), (0, BulkAttr.cmnFlags, "CMN_FLAGS"),
    (0, BulkAttr.cmnFileID, "CMN_FILEID"), (1, BulkAttr.dirMountStatus, "DIR_MOUNTSTATUS"),
    (2, BulkAttr.fileLinkCount, "FILE_LINKCOUNT"), (2, BulkAttr.fileTotalSize, "FILE_TOTALSIZE"),
    (2, BulkAttr.fileAllocSize, "FILE_ALLOCSIZE"), (2, BulkAttr.fileDataLength, "FILE_DATALENGTH"),
    (2, BulkAttr.fileDataAlloc, "FILE_DATAALLOCSIZE"), (2, BulkAttr.fileRsrcLength, "FILE_RSRCLENGTH"),
    (2, BulkAttr.fileRsrcAlloc, "FILE_RSRCALLOCSIZE"), (3, BulkAttr.extPrivateSize, "CMNEXT_PRIVATESIZE"),
    (3, BulkAttr.extLinkID, "CMNEXT_LINKID"), (3, BulkAttr.extRealDevID, "CMNEXT_REALDEVID"),
    (3, BulkAttr.extCloneID, "CMNEXT_CLONEID"), (3, BulkAttr.extExtFlags, "CMNEXT_EXT_FLAGS"),
    (3, BulkAttr.extCloneRefcnt, "CMNEXT_CLONE_REFCNT"),
]

func optionName(_ o: UInt64) -> String {
    var parts: [String] = []
    if o & BulkAttr.optCmnExtended != 0 { parts.append("ATTR_CMN_EXTENDED") }
    if o & BulkAttr.optPackInval != 0 { parts.append("PACK_INVAL_ATTRS") }
    if o & BulkAttr.optReturnRealDev != 0 { parts.append("RETURN_REALDEV") }
    return parts.isEmpty ? "0" : parts.joined(separator: "|")
}

/// Walk a tree with getattrlistbulk using one request, tallying which attributes come back per type.
func probeTree(_ root: String, _ req: BulkRequest) -> (err: Int32, perType: [SpikeObjType: (n: Int, got: [String: Int])], sample: [SpikeEntry]) {
    let lister = BulkLister(request: req)
    var perType: [SpikeObjType: (n: Int, got: [String: Int])] = [:]
    var sample: [SpikeEntry] = []
    var stack = [root]
    var firstErr: Int32 = 0
    spikeSetMaterialize(off: true)
    while let dir = stack.popLast() {
        let (fd, oerr) = spikeOpenDir(dir)
        if fd < 0 { if dir == root { return (oerr, [:], []) }; continue }
        let err = lister.list(fd: fd) { e, name in
            let s = String(decoding: name, as: UTF8.self)
            e.path = dir + "/" + s
            var t = perType[e.type] ?? (0, [:])
            t.n += 1
            let masks = [e.returned.0, e.returned.1, e.returned.2, e.returned.3]
            for a in attrNames where masks[a.group] & a.bit != 0 { t.got[a.name, default: 0] += 1 }
            perType[e.type] = t
            if e.type == .dir && e.mountStatus & BulkAttr.mntPoint == 0 && !e.isDataless { stack.append(e.path) }
            sample.append(e)
        }
        close(fd)
        if err != 0 && firstErr == 0 { firstErr = err; if dir == root { return (err, [:], []) } }
    }
    return (firstErr, perType, sample)
}

extension MDS.Scan {
    struct ScanProbe: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "probe", abstract: "Which getattrlistbulk option flags are needed, and which attributes come back per object type.")
        @Argument var path: String
        @Option(help: "Sample file entries to print per variant.") var sampleCount: Int = 0

        func run() throws {
            let base = BulkRequest.forSet(.full, realDev: false)
            var noExt = base; noExt.ext = 0
            let variants: [(String, BulkRequest)] = [
                ("full attrs, options 0", { var r = base; r.options = 0; return r }()),
                ("full attrs, CMN_EXTENDED", { var r = base; r.options = BulkAttr.optCmnExtended; return r }()),
                ("full attrs, CMN_EXTENDED|PACK_INVAL", { var r = base; r.options = BulkAttr.optCmnExtended | BulkAttr.optPackInval; return r }()),
                ("full attrs, CMN_EXTENDED|RETURN_REALDEV", { var r = base; r.options = BulkAttr.optCmnExtended | BulkAttr.optReturnRealDev; return r }()),
                ("no cmnext attrs, options 0", { var r = noExt; r.options = 0; return r }()),
                ("no CMN_RETURNED_ATTRS", { var r = noExt; r.common &= ~BulkAttr.cmnReturned; r.options = 0; return r }()),
            ]
            for (label, req) in variants {
                let (err, perType, sample) = probeTree(path, req)
                print("== \(label) [options \(optionName(req.options))]: \(err == 0 ? "ok" : "FAILED \(errnoName(err))")")
                for (t, v) in perType.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                    let got = attrNames.compactMap { a -> String? in
                        guard let c = v.got[a.name] else { return nil }
                        return c == v.n ? a.name : "\(a.name)(\(c)/\(v.n))"
                    }
                    print("  \(t) n=\(v.n): " + got.joined(separator: " "))
                }
                for e in sample.filter({ $0.type == .file }).sorted(by: { $0.path < $1.path }).prefix(sampleCount) {
                    print("    sample alloc=\(e.allocSize) private=\(e.privateSize) cloneID=\(e.cloneID) refcnt=\(e.cloneRefCount) ext=\(e.extFlags) dev=\(e.devID) realdev=\(e.realDevID) linkID=\(e.linkID) \(e.path)")
                }
            }
        }
    }

    struct ScanErrno: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "errno", abstract: "Report the errno from open + getattrlistbulk and from FileManager for each path.")
        @Argument var paths: [String]

        func run() throws {
            spikeSetMaterialize(off: true)
            let lister = BulkLister(request: BulkRequest.forSet(.minimal, realDev: false))
            for p in paths {
                var st = stat()
                let lerr: Int32 = lstat(p, &st) == 0 ? 0 : errno
                let (fd, oerr) = spikeOpenDir(p)
                var berr: Int32 = 0
                var n = 0
                if fd >= 0 {
                    berr = lister.list(fd: fd) { _, _ in n += 1 }
                    close(fd)
                }
                var fmErr = "ok"
                do { _ = try FileManager.default.contentsOfDirectory(atPath: p) } catch {
                    let ns = error as NSError
                    fmErr = "\(errnoName(spikePOSIXErrno(error))) (Cocoa \(ns.code))"
                }
                print("\(p): lstat=\(lerr == 0 ? "ok" : errnoName(lerr)) open=\(fd >= 0 ? "ok" : errnoName(oerr)) bulk=\(berr == 0 ? "ok(\(n))" : errnoName(berr)) fm=\(fmErr)")
            }
        }
    }

    struct ScanDataless: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "dataless",
            abstract: "Find dataless files and folders with materialization off, then time listing a dataless folder with the policy off.")
        @Argument var path: String
        @Option(help: "Max dataless folders to try listing.") var tries: Int = 3
        @Option(help: "Max dataless files to try reading (policy off).") var readTries: Int = 0

        func run() throws {
            print("policy before: thread=\(spikeGetMaterialize()) process=\(spikeGetMaterialize(scope: 0))")
            let rc = spikeSetMaterialize(off: true)
            print("setiopolicy_np(MATERIALIZE_DATALESS_FILES, THREAD, OFF) = \(rc); thread now \(spikeGetMaterialize())")
            var o = SpikeScanOptions(); o.collect = true; o.workers = 1
            let r = SpikeScanner.scanBlocking(root: path, options: o)
            let dlFiles = r.collected.filter { $0.isDataless && $0.type != .dir }
            print("scan: entries=\(r.entries) dataless files=\(dlFiles.count) dataless dirs=\(r.datalessDirs.count) wall=\(String(format: "%.2f", r.wallSeconds))s")
            print("dataless files alloc sum=\(dlFiles.reduce(Int64(0)) { $0 + max($1.allocSize, 0) }) logical sum=\(dlFiles.reduce(Int64(0)) { $0 + max($1.logicalSize, 0) })")
            for f in dlFiles.prefix(5) { print("  file alloc=\(f.allocSize) logical=\(f.logicalSize) flags=\(String(format: "0x%x", f.flags)) \(f.path)") }
            // Listing a dataless directory with the policy OFF on this thread must fail fast.
            for d in r.datalessDirs.prefix(tries) {
                let t0 = spikeNow()
                let (fd, oerr) = spikeOpenDir(d)
                var berr: Int32 = 0, n = 0
                if fd >= 0 {
                    let lister = BulkLister(request: BulkRequest.forSet(.minimal, realDev: false))
                    berr = lister.list(fd: fd) { _, _ in n += 1 }
                    close(fd)
                }
                var fmErr = "ok"
                do { _ = try FileManager.default.contentsOfDirectory(atPath: d) } catch { fmErr = errnoName(spikePOSIXErrno(error)) }
                let ms = (spikeNow() - t0) * 1000
                var st = stat()
                let still = lstat(d, &st) == 0 && st.st_flags & 0x4000_0000 != 0
                print(String(format: "  dir open=%@ bulk=%@ entries=%d fm=%@ %.1f ms, still dataless=%@: %@",
                             fd >= 0 ? "ok" : errnoName(oerr), berr == 0 ? "ok" : errnoName(berr), n, fmErr, ms, still ? "yes" : "NO", d))
            }
            for d in r.datalessDirs.prefix(20) { print("  dataless dir: \(d)") }
            // Reading a dataless FILE with the policy OFF must fail fast without fetching.
            // Smallest files first, so a policy failure costs as little download as possible.
            for f in dlFiles.sorted(by: { $0.logicalSize < $1.logicalSize }).prefix(readTries) {
                let t0 = spikeNow()
                let fd = open(f.path, O_RDONLY | O_NOFOLLOW)
                let oerr = fd < 0 ? errno : 0
                var rerr: Int32 = 0
                var got = 0
                if fd >= 0 {
                    var byte: UInt8 = 0
                    got = read(fd, &byte, 1)
                    if got < 0 { rerr = errno }
                    close(fd)
                }
                let ms = (spikeNow() - t0) * 1000
                var st = stat()
                let still = lstat(f.path, &st) == 0 && st.st_flags & 0x4000_0000 != 0
                print(String(format: "  read file (policy off): open=%@ read=%@ %.1f ms, still dataless=%@ blocks=%lld: %@",
                             fd >= 0 ? "ok" : errnoName(oerr), got >= 0 ? "\(got) bytes" : errnoName(rerr), ms,
                             still ? "yes" : "NO", Int64(st.st_blocks), f.path))
            }
        }
    }

    struct ScanNoMaterialize: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "nomat",
            abstract: "Run a command with the PROCESS-scope dataless policy off (tests whether it survives exec), e.g. mds scan nomat -- du -sk ~")
        @Argument(parsing: .captureForPassthrough) var command: [String]

        func run() throws {
            let cmd = command.first == "--" ? Array(command.dropFirst()) : command
            guard !cmd.isEmpty else { throw ValidationError("no command") }
            let rc = spikeSetMaterialize(off: true, scope: 0)
            fputs("nomat: process policy set rc=\(rc) now=\(spikeGetMaterialize(scope: 0))\n", stderr)
            var argv: [UnsafeMutablePointer<CChar>?] = cmd.map { strdup($0) } + [nil]
            execvp(cmd[0], &argv)
            perror("execvp")
            throw ExitCode(127)
        }
    }

    struct ScanCompare: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "compare", abstract: "Per-case accuracy table on the fixture: ground truth vs scanner A vs scanner B.")
        @Argument var fixture: String = "/Volumes/MDSFixture"
        @Option(help: "Ground truth file written by make-fixtures.sh.") var expected: String = "build/fixtures/expected.txt"

        func run() throws {
            var truth: [String: [String]] = [:]
            var order: [String] = []
            if let text = try? String(contentsOfFile: expected, encoding: .utf8) {
                for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                    let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                    if f.count == 4, Int(f[1]) != nil { truth[f[0]] = Array(f[1...]); order.append(f[0]) }
                }
            }
            if order.isEmpty {
                order = (try FileManager.default.contentsOfDirectory(atPath: fixture)).filter { !$0.hasPrefix(".") }.sorted()
            }
            print("| case | statfs delta | du -sk | stat %b | A raw | A hl-dedup | A clone b1 | A clone b2 | B raw | B hl-dedup | A notes | B notes |")
            print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---|")
            func notes(_ r: SpikeScanResult) -> String {
                var n: [String] = []
                if !r.errors.isEmpty {
                    var by: [Int32: Int] = [:]; for e in r.errors { by[e.errno, default: 0] += 1 }
                    n.append(by.map { "\(errnoName($0.key))×\($0.value)" }.joined(separator: ","))
                }
                if !r.mountPoints.isEmpty { n.append("mount×\(r.mountPoints.count) via \(Set(r.mountPoints.map(\.how)).sorted().joined(separator: "/"))") }
                if r.missingAlloc > 0 { n.append("missing alloc×\(r.missingAlloc)") }
                if r.hardLinkGroups > 0 { n.append("hl groups \(r.hardLinkGroups)") }
                if r.cloneFamilies > 0 || r.mayShare > 0 { n.append("mayShare \(r.mayShare), families \(r.cloneFamilies)") }
                n.append("\(r.entries) entries")
                return n.joined(separator: "; ")
            }
            for c in order {
                let root = fixture + "/" + c
                var a = SpikeScanOptions(); a.engine = .bulk
                var b = SpikeScanOptions(); b.engine = .fm
                let ra = SpikeScanner.scanBlocking(root: root, options: a)
                let rb = SpikeScanner.scanBlocking(root: root, options: b)
                let t = truth[c] ?? ["?", "?", "?"]
                print("| \(c) | \(t[0]) | \(t[1]) | \(t[2]) | \(ra.allocRaw / 1024) | \(ra.allocHardlinkDeduped / 1024) | \(ra.allocCloneAware / 1024) | \(ra.allocCloneAwarePrivate / 1024) | \(rb.allocRaw / 1024) | \(rb.allocHardlinkDeduped / 1024) | \(notes(ra)) | \(notes(rb)) |")
            }
            print("\nAll sizes in KiB.")
        }
    }

    struct ScanBench: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "bench", abstract: "Speed table: engines x pools x worker counts on one or more roots, plus du -sk.")
        @Argument var roots: [String]
        @Option(help: "Comma-separated worker counts.") var workers: String = "1,2,4,8,0"
        @Option(help: "Comma-separated engines.") var engines: String = "bulk,fm"
        @Option(help: "Comma-separated pools.") var pools: String = "threads,tasks"
        @Option(help: "Bulk attribute set.") var attrs: String = "clone"
        @Option(help: "Runs per configuration (best is reported; first run warms the cache).") var runs: Int = 2
        @Flag(help: "Skip du -sk.") var noDu = false

        func run() throws {
            let cores = ProcessInfo.processInfo.activeProcessorCount
            let ws = workers.split(separator: ",").compactMap { Int($0) }.map { $0 == 0 ? cores : $0 }
            print("| root | engine | pool | workers | entries | best wall s | entries/s | alloc deduped KiB | errors |")
            print("|---|---|---|---:|---:|---:|---:|---:|---:|")
            for root in roots {
                for en in engines.split(separator: ",").map(String.init) {
                    for pl in pools.split(separator: ",").map(String.init) {
                        for w in ws {
                            if en == "fmenum" && (w > 1 || pl == "tasks") { continue }
                            var o = SpikeScanOptions()
                            o.engine = SpikeEngine(rawValue: en)!; o.pool = SpikePool(rawValue: pl)!; o.workers = w
                            o.attrs = SpikeAttrSet(rawValue: attrs)!
                            var best: SpikeScanResult?
                            for _ in 0..<max(runs, 1) {
                                let r = SpikeScanner.scanBlocking(root: root, options: o)
                                if best == nil || r.wallSeconds < best!.wallSeconds { best = r }
                            }
                            let r = best!
                            print(String(format: "| %@ | %@ | %@ | %d | %d | %.3f | %.0f | %lld | %d |", root, en, pl, w, r.entries, r.wallSeconds,
                                         r.entriesPerSecond, r.allocHardlinkDeduped / 1024, r.errors.count))
                            fflush(stdout)
                        }
                    }
                }
                if !noDu {
                    var bestDu = Double.infinity
                    var duOut = ""
                    for _ in 0..<max(runs, 1) {
                        let t0 = spikeNow()
                        duOut = runNoMatDu(root)
                        bestDu = min(bestDu, spikeNow() - t0)
                    }
                    print(String(format: "| %@ | du -sk | - | 1 | - | %.3f | - | %@ | - |", root, bestDu, duOut))
                    fflush(stdout)
                }
            }
        }
    }
}

/// du -sk with the process-scope dataless policy off (set in the child before exec via `mds scan nomat`).
func runNoMatDu(_ root: String) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    if !FileManager.default.isExecutableFile(atPath: p.executableURL!.path) {
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", root]
    } else {
        p.arguments = ["scan", "nomat", "--", "/usr/bin/du", "-sk", root]
    }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try? p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\t").first.map(String.init) ?? "?"
}
