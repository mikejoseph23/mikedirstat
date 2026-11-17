// Milestone 2 spike: scanner A, getattrlistbulk(2). Throwaway quality.

import Darwin
import Foundation

public enum BulkAttr {
    // Common attributes (attr.h). RETURNED_ATTRS is packed first, ERROR right after it,
    // then the rest in bit order.
    public static let cmnName: UInt32 = 0x0000_0001
    public static let cmnDevID: UInt32 = 0x0000_0002
    public static let cmnObjType: UInt32 = 0x0000_0008
    public static let cmnModTime: UInt32 = 0x0000_0400
    public static let cmnFlags: UInt32 = 0x0004_0000
    public static let cmnFileID: UInt32 = 0x0200_0000
    public static let cmnError: UInt32 = 0x2000_0000
    public static let cmnReturned: UInt32 = 0x8000_0000
    // Directory attributes.
    public static let dirMountStatus: UInt32 = 0x0000_0004
    // File attributes.
    public static let fileLinkCount: UInt32 = 0x0000_0001
    public static let fileTotalSize: UInt32 = 0x0000_0002
    public static let fileAllocSize: UInt32 = 0x0000_0004
    public static let fileDataLength: UInt32 = 0x0000_0200
    public static let fileDataAlloc: UInt32 = 0x0000_0400
    public static let fileRsrcLength: UInt32 = 0x0000_1000
    public static let fileRsrcAlloc: UInt32 = 0x0000_2000
    // Extended common attributes (forkattr slot, needs FSOPT_ATTR_CMN_EXTENDED).
    public static let extPrivateSize: UInt32 = 0x0000_0008
    public static let extLinkID: UInt32 = 0x0000_0010
    public static let extRealDevID: UInt32 = 0x0000_0040
    public static let extCloneID: UInt32 = 0x0000_0100
    public static let extExtFlags: UInt32 = 0x0000_0200
    public static let extCloneRefcnt: UInt32 = 0x0000_1000
    // Options.
    public static let optNoFollow: UInt64 = 0x0000_0001
    public static let optPackInval: UInt64 = 0x0000_0008
    public static let optCmnExtended: UInt64 = 0x0000_0020
    public static let optReturnRealDev: UInt64 = 0x0000_0200

    public static let mntPoint: UInt32 = 0x1
    public static let mntTrigger: UInt32 = 0x2
}

public struct BulkRequest: Sendable {
    public var common: UInt32
    public var dir: UInt32
    public var file: UInt32
    public var ext: UInt32
    public var options: UInt64

    public static func forSet(_ set: SpikeAttrSet, realDev: Bool) -> BulkRequest {
        var r = BulkRequest(
            common: BulkAttr.cmnReturned | BulkAttr.cmnError | BulkAttr.cmnName | BulkAttr.cmnDevID | BulkAttr.cmnObjType
                | BulkAttr.cmnModTime | BulkAttr.cmnFlags | BulkAttr.cmnFileID,
            dir: BulkAttr.dirMountStatus,
            file: BulkAttr.fileLinkCount | BulkAttr.fileTotalSize | BulkAttr.fileAllocSize,
            ext: 0, options: 0)
        switch set {
        case .minimal: break
        case .flags:
            r.ext = BulkAttr.extExtFlags
        case .clone:
            r.ext = BulkAttr.extPrivateSize | BulkAttr.extLinkID | BulkAttr.extCloneID | BulkAttr.extExtFlags | BulkAttr.extCloneRefcnt
        case .full:
            r.ext = BulkAttr.extPrivateSize | BulkAttr.extLinkID | BulkAttr.extRealDevID | BulkAttr.extCloneID
                | BulkAttr.extExtFlags | BulkAttr.extCloneRefcnt
            r.file |= BulkAttr.fileDataLength | BulkAttr.fileDataAlloc | BulkAttr.fileRsrcLength | BulkAttr.fileRsrcAlloc
        }
        if r.ext != 0 { r.options |= BulkAttr.optCmnExtended }
        if realDev { r.options |= BulkAttr.optReturnRealDev }
        return r
    }
}

/// Open a directory for listing without following symlinks. Paths at or beyond PATH_MAX are
/// opened one component at a time with openat.
public func spikeOpenDir(_ path: String) -> (fd: Int32, errno: Int32) {
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    if path.utf8.count < Int(PATH_MAX) - 1 {
        let fd = open(path, flags)
        return (fd, fd < 0 ? errno : 0)
    }
    var fd = open("/", flags)
    if fd < 0 { return (fd, errno) }
    for comp in path.split(separator: "/", omittingEmptySubsequences: true) {
        let next = openat(fd, String(comp), flags)
        let err = errno
        close(fd)
        if next < 0 { return (-1, err) }
        fd = next
    }
    return (fd, 0)
}

public final class BulkLister: @unchecked Sendable {
    let req: BulkRequest
    var attrList: attrlist
    let bufSize = 256 * 1024
    let buf: UnsafeMutableRawPointer

    public init(request: BulkRequest) {
        req = request
        attrList = attrlist()
        attrList.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = request.common
        attrList.dirattr = request.dir
        attrList.fileattr = request.file
        attrList.forkattr = request.ext
        buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
    }

    deinit { buf.deallocate() }

    /// Lists one open directory. Calls `body` for every entry with its raw name bytes.
    /// Returns 0 or the errno of a failed getattrlistbulk call.
    public func list(fd: Int32, _ body: (inout SpikeEntry, UnsafeRawBufferPointer) -> Void) -> Int32 {
        while true {
            let n = getattrlistbulk(fd, &attrList, buf, bufSize, req.options)
            if n < 0 { return errno }
            if n == 0 { return 0 }
            var p = UnsafeRawPointer(buf)
            for _ in 0..<n {
                let len = Int(p.loadUnaligned(as: UInt32.self))
                var e = SpikeEntry()
                let name = parse(p, into: &e)
                body(&e, name)
                p += len
            }
        }
    }

    @inline(__always)
    func parse(_ base: UnsafeRawPointer, into e: inout SpikeEntry) -> UnsafeRawBufferPointer {
        var q = base + 4
        let rCommon = q.loadUnaligned(as: UInt32.self)
        let rDir = q.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
        let rFile = q.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
        let rExt = q.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
        e.returned = (rCommon, rDir, rFile, rExt)
        q += 20
        if rCommon & BulkAttr.cmnError != 0 { e.error = Int32(bitPattern: q.loadUnaligned(as: UInt32.self)); q += 4 }
        var name = UnsafeRawBufferPointer(start: nil, count: 0)
        if rCommon & BulkAttr.cmnName != 0 {
            let off = Int(q.loadUnaligned(as: Int32.self))
            let nlen = Int(q.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            name = UnsafeRawBufferPointer(start: q + off, count: max(nlen - 1, 0))
            q += 8
        }
        if rCommon & BulkAttr.cmnDevID != 0 { e.devID = q.loadUnaligned(as: Int32.self); q += 4 }
        var objType: UInt32 = 0
        if rCommon & BulkAttr.cmnObjType != 0 { objType = q.loadUnaligned(as: UInt32.self); q += 4 }
        switch objType {
        case 1: e.type = .file      // VREG
        case 2: e.type = .dir       // VDIR
        case 5: e.type = .symlink   // VLNK
        default: e.type = .other
        }
        if rCommon & BulkAttr.cmnModTime != 0 { e.modSec = q.loadUnaligned(as: Int64.self); q += 16 }
        if rCommon & BulkAttr.cmnFlags != 0 { e.flags = q.loadUnaligned(as: UInt32.self); q += 4 }
        if rCommon & BulkAttr.cmnFileID != 0 { e.fileID = q.loadUnaligned(as: UInt64.self); q += 8 }

        if rDir & BulkAttr.dirMountStatus != 0 { e.mountStatus = q.loadUnaligned(as: UInt32.self); q += 4 }

        if rFile & BulkAttr.fileLinkCount != 0 { e.linkCount = q.loadUnaligned(as: UInt32.self); q += 4 }
        if rFile & BulkAttr.fileTotalSize != 0 { e.logicalSize = q.loadUnaligned(as: Int64.self); q += 8 }
        if rFile & BulkAttr.fileAllocSize != 0 { e.allocSize = q.loadUnaligned(as: Int64.self); q += 8 }
        if rFile & BulkAttr.fileDataLength != 0 { q += 8 }
        if rFile & BulkAttr.fileDataAlloc != 0 { e.dataAlloc = q.loadUnaligned(as: Int64.self); q += 8 }
        if rFile & BulkAttr.fileRsrcLength != 0 { e.rsrcLogical = q.loadUnaligned(as: Int64.self); q += 8 }
        if rFile & BulkAttr.fileRsrcAlloc != 0 { e.rsrcAlloc = q.loadUnaligned(as: Int64.self); q += 8 }

        if rExt & BulkAttr.extPrivateSize != 0 { e.privateSize = q.loadUnaligned(as: Int64.self); q += 8 }
        if rExt & BulkAttr.extLinkID != 0 { e.linkID = q.loadUnaligned(as: UInt64.self); q += 8 }
        if rExt & BulkAttr.extRealDevID != 0 { e.realDevID = q.loadUnaligned(as: Int32.self); q += 4 }
        if rExt & BulkAttr.extCloneID != 0 { e.cloneID = q.loadUnaligned(as: UInt64.self); q += 8 }
        if rExt & BulkAttr.extExtFlags != 0 { e.extFlags = q.loadUnaligned(as: UInt64.self); e.hasExtFlags = true; q += 8 }
        if rExt & BulkAttr.extCloneRefcnt != 0 { e.cloneRefCount = q.loadUnaligned(as: UInt32.self); q += 4 }
        return name
    }
}
