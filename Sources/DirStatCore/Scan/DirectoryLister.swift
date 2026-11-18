import Darwin

/// `getattrlistbulk` constants (sys/attr.h, sys/vnode.h, sys/stat.h). Spelled out because the
/// Swift overlay does not import every macro.
enum Attr {
    // Common attributes. RETURNED_ATTRS is packed first, ERROR right after it, then the rest
    // in bit order.
    static let cmnName: UInt32 = 0x0000_0001
    static let cmnDevID: UInt32 = 0x0000_0002
    static let cmnObjType: UInt32 = 0x0000_0008
    static let cmnModTime: UInt32 = 0x0000_0400
    static let cmnFlags: UInt32 = 0x0004_0000
    static let cmnFileID: UInt32 = 0x0200_0000
    static let cmnError: UInt32 = 0x2000_0000
    static let cmnReturned: UInt32 = 0x8000_0000
    static let dirMountStatus: UInt32 = 0x0000_0004
    static let fileLinkCount: UInt32 = 0x0000_0001
    static let fileTotalSize: UInt32 = 0x0000_0002
    static let fileAllocSize: UInt32 = 0x0000_0004
    /// `ATTR_CMNEXT_EXT_FLAGS`, in the fork slot; needs `FSOPT_ATTR_CMN_EXTENDED`.
    static let extExtFlags: UInt32 = 0x0000_0200
    static let optCmnExtended: UInt64 = 0x0000_0020

    static let mntPoint: UInt32 = 0x1      // DIR_MNTSTATUS_MNTPOINT
    static let mntTrigger: UInt32 = 0x2    // DIR_MNTSTATUS_TRIGGER (autofs: entering would mount)
    static let sfDataless: UInt32 = 0x4000_0000
    static let sfFirmlink: UInt32 = 0x0080_0000
    static let efMayShareBlocks: UInt64 = 0x1
    static let efSharesAllBlocks: UInt64 = 0x40

    static let vreg: UInt32 = 1
    static let vdir: UInt32 = 2
    static let vlnk: UInt32 = 5
}

/// One parsed `getattrlistbulk` entry. Optional attributes are only valid when their bit is
/// in the returned mask (no `FSOPT_PACK_INVAL_ATTRS`, so missing means missing).
struct RawEntry {
    var error: Int32 = 0
    var hasType = false
    var objType: UInt32 = 0
    var devID: Int32 = 0
    var modSec: Int64 = 0
    var flags: UInt32 = 0
    var hasFileID = false
    var fileID: UInt64 = 0
    var mountStatus: UInt32 = 0
    var linkCount: UInt32 = 0
    var hasLogical = false
    var logical: Int64 = 0
    var hasAlloc = false
    var alloc: Int64 = 0
    var hasExtFlags = false
    var extFlags: UInt64 = 0
}

/// The locked listing API (architecture decisions, "Scanner"): `getattrlistbulk` with options
/// `FSOPT_ATTR_CMN_EXTENDED` only, never `FSOPT_PACK_INVAL_ATTRS` or `FSOPT_RETURN_REALDEV`;
/// entries are parsed by their returned-attributes mask; no private size or clone ID.
/// One lister per worker thread (it owns a 256 KiB buffer).
final class DirectoryLister {
    static let options: UInt64 = Attr.optCmnExtended
    private var attrList: attrlist
    private let bufSize = 256 * 1024
    private let buf: UnsafeMutableRawPointer

    init() {
        attrList = attrlist()
        attrList.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = Attr.cmnReturned | Attr.cmnError | Attr.cmnName | Attr.cmnDevID | Attr.cmnObjType
            | Attr.cmnModTime | Attr.cmnFlags | Attr.cmnFileID
        attrList.dirattr = Attr.dirMountStatus
        attrList.fileattr = Attr.fileLinkCount | Attr.fileTotalSize | Attr.fileAllocSize
        attrList.forkattr = Attr.extExtFlags
        buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
    }

    deinit { buf.deallocate() }

    static let cancelledResult: Int32 = -1

    /// Lists one open directory, calling `body` per entry with its raw name bytes.
    /// Returns 0, `cancelledResult` when `isCancelled` became true between calls, or the errno
    /// of a failed call (`EINTR` is retried up to 3 times).
    func list(fd: Int32, isCancelled: () -> Bool, _ body: (inout RawEntry, UnsafeRawBufferPointer) -> Void) -> Int32 {
        var interrupts = 0
        while true {
            if isCancelled() { return DirectoryLister.cancelledResult }
            let n = getattrlistbulk(fd, &attrList, buf, bufSize, DirectoryLister.options)
            if n < 0 {
                let e = errno
                if e == EINTR && interrupts < 3 { interrupts += 1; continue }
                return e
            }
            if n == 0 { return 0 }
            var p = UnsafeRawPointer(buf)
            for _ in 0 ..< n {
                let len = Int(p.loadUnaligned(as: UInt32.self))
                var e = RawEntry()
                let name = DirectoryLister.parse(p, into: &e)
                body(&e, name)
                p += len
            }
        }
    }

    @inline(__always)
    static func parse(_ base: UnsafeRawPointer, into e: inout RawEntry) -> UnsafeRawBufferPointer {
        var q = base + 4
        let rCommon = q.loadUnaligned(as: UInt32.self)
        let rDir = q.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
        let rFile = q.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
        let rExt = q.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
        q += 20
        if rCommon & Attr.cmnError != 0 { e.error = Int32(bitPattern: q.loadUnaligned(as: UInt32.self)); q += 4 }
        var name = UnsafeRawBufferPointer(start: nil, count: 0)
        if rCommon & Attr.cmnName != 0 {
            let off = Int(q.loadUnaligned(as: Int32.self))
            let nlen = Int(q.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            name = UnsafeRawBufferPointer(start: q + off, count: max(nlen - 1, 0))
            q += 8
        }
        if rCommon & Attr.cmnDevID != 0 { e.devID = q.loadUnaligned(as: Int32.self); q += 4 }
        if rCommon & Attr.cmnObjType != 0 { e.objType = q.loadUnaligned(as: UInt32.self); e.hasType = true; q += 4 }
        if rCommon & Attr.cmnModTime != 0 { e.modSec = q.loadUnaligned(as: Int64.self); q += 16 }
        if rCommon & Attr.cmnFlags != 0 { e.flags = q.loadUnaligned(as: UInt32.self); q += 4 }
        if rCommon & Attr.cmnFileID != 0 { e.fileID = q.loadUnaligned(as: UInt64.self); e.hasFileID = true; q += 8 }
        if rDir & Attr.dirMountStatus != 0 { e.mountStatus = q.loadUnaligned(as: UInt32.self); q += 4 }
        if rFile & Attr.fileLinkCount != 0 { e.linkCount = q.loadUnaligned(as: UInt32.self); q += 4 }
        if rFile & Attr.fileTotalSize != 0 { e.logical = q.loadUnaligned(as: Int64.self); e.hasLogical = true; q += 8 }
        if rFile & Attr.fileAllocSize != 0 { e.alloc = q.loadUnaligned(as: Int64.self); e.hasAlloc = true; q += 8 }
        if rExt & Attr.extExtFlags != 0 { e.extFlags = q.loadUnaligned(as: UInt64.self); e.hasExtFlags = true; q += 8 }
        return name
    }
}
