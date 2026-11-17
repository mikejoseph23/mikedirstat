import ArgumentParser
import Darwin
import DirStatCore
import Foundation

extension MDS.Scan {
    struct ScanMounts: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "mounts",
            abstract: "List one directory's subdirectories with mount status, firmlink flag, bulk dev IDs (logical and real) and the fstat dev of each.")
        @Argument var paths: [String]

        func run() throws {
            spikeSetMaterialize(off: true)
            for path in paths {
                var pst = stat()
                lstat(path, &pst)
                print("== \(path) (lstat dev \(pst.st_dev))")
                for realDev in [false, true] {
                    let lister = BulkLister(request: BulkRequest.forSet(.full, realDev: realDev))
                    let (fd, err) = spikeOpenDir(path)
                    guard fd >= 0 else { print("  open failed \(errnoName(err))"); continue }
                    var rows: [String] = []
                    _ = lister.list(fd: fd) { e, name in
                        guard e.type == .dir else { return }
                        let s = String(decoding: name, as: UTF8.self)
                        let child = (path == "/" ? "" : path) + "/" + s
                        let (cfd, cerr) = spikeOpenDir(child)
                        var cst = stat()
                        var fdev = "open \(errnoName(cerr))"
                        if cfd >= 0 { fstat(cfd, &cst); fdev = "\(cst.st_dev)"; close(cfd) }
                        let tags = [e.mountStatus & BulkAttr.mntPoint != 0 ? "MNTPOINT" : nil,
                                    e.mountStatus & BulkAttr.mntTrigger != 0 ? "TRIGGER" : nil,
                                    e.isFirmlink ? "FIRMLINK" : nil, e.isDataless ? "DATALESS" : nil]
                            .compactMap { $0 }.joined(separator: ",")
                        rows.append("  \(s): bulkdev=\(e.devID) realdevid=\(e.realDevID) fstatdev=\(fdev) \(tags)")
                    }
                    close(fd)
                    print(" [FSOPT_RETURN_REALDEV \(realDev ? "on" : "off")]")
                    rows.sorted().forEach { print($0) }
                }
            }
        }
    }

    struct ScanFallback: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "fallback",
            abstract: "Non-APFS check: which attributes come back, and how close logical size rounded up to the volume block size is to the real allocated size.")
        @Argument var path: String

        func run() throws {
            spikeSetMaterialize(off: true)
            var sf = statfs()
            guard statfs(path, &sf) == 0 else { throw ValidationError("statfs failed: \(errnoName(errno))") }
            let fsType = withUnsafeBytes(of: sf.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let bsize = Int64(sf.f_bsize)
            print("fs=\(fsType) f_bsize=\(sf.f_bsize) f_iosize=\(sf.f_iosize) used=\((Int64(sf.f_blocks) - Int64(sf.f_bfree)) * bsize / 1024) KiB")
            var o = SpikeScanOptions(); o.collect = true; o.attrs = .full
            let r = SpikeScanner.scanBlocking(root: path, options: o)
            var files = 0, withAlloc = 0, exact = 0
            var sumAlloc: Int64 = 0, sumRounded: Int64 = 0, sumLogical: Int64 = 0
            for e in r.collected where e.type == .file {
                files += 1
                let logical = max(e.logicalSize, 0)
                let rounded = (logical + bsize - 1) / bsize * bsize
                sumLogical += logical; sumRounded += rounded
                if e.returned.2 & BulkAttr.fileAllocSize != 0 {
                    withAlloc += 1; sumAlloc += e.allocSize
                    if e.allocSize == rounded { exact += 1 }
                }
            }
            print("files=\(files) returned ALLOCSIZE=\(withAlloc) rounded==alloc for \(exact)")
            print("sum logical=\(sumLogical / 1024) KiB, rounded-up logical=\(sumRounded / 1024) KiB, returned alloc=\(sumAlloc / 1024) KiB, raw total=\(r.allocRaw / 1024) KiB")
            print("errors=\(r.errors.count) missing alloc=\(r.missingAlloc)")
        }
    }
}
