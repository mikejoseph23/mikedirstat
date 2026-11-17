// Milestone 2 spike: shared types for the prototype scanners. Throwaway quality; the
// findings in spike-apfs-sizes-findings.md are the deliverable. Milestone 5 rewrites this.

import Foundation

public enum SpikeObjType: UInt8, Sendable {
    case file, dir, symlink, other
}

/// One directory entry as reported by either engine. Fields an engine cannot supply stay at
/// their sentinel (-1 for sizes, 0 for IDs).
public struct SpikeEntry: Sendable {
    public var path = ""
    public var type: SpikeObjType = .other
    public var error: Int32 = 0
    public var devID: Int32 = 0
    public var realDevID: Int32 = 0
    public var fileID: UInt64 = 0
    public var linkID: UInt64 = 0
    public var linkCount: UInt32 = 0
    public var modSec: Int64 = 0
    public var flags: UInt32 = 0
    public var mountStatus: UInt32 = 0
    public var allocSize: Int64 = -1
    public var logicalSize: Int64 = -1
    public var dataAlloc: Int64 = -1
    public var rsrcLogical: Int64 = -1
    public var rsrcAlloc: Int64 = -1
    public var privateSize: Int64 = -1
    public var cloneID: UInt64 = 0
    public var cloneRefCount: UInt32 = 0
    public var extFlags: UInt64 = 0
    public var hasExtFlags = false
    public var mayShare: Bool?
    /// FileManager engine only: description of fileResourceIdentifierKey.
    public var resourceID: String = ""
    /// Raw returned-attribute masks (bulk engine): common, dir, file, cmnext.
    public var returned: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
    public var isMountPoint = false
    public var isDataless: Bool { flags & 0x4000_0000 != 0 }   // SF_DATALESS
    public var isFirmlink: Bool { flags & 0x0080_0000 != 0 }   // SF_FIRMLINK
    public var isCompressed: Bool { flags & 0x20 != 0 }        // UF_COMPRESSED
    public init() {}
}

public enum SpikeEngine: String, Sendable, CaseIterable {
    case bulk, fm, fmenum
}

public enum SpikePool: String, Sendable, CaseIterable {
    case threads, tasks
}

/// Which getattrlistbulk attribute set to request.
public enum SpikeAttrSet: String, Sendable, CaseIterable {
    /// name, type, ids, link count, mtime, flags, mount status, allocated and logical size.
    case minimal
    /// minimal plus extended flags only (clone/sparse/purgeable bits, no private size or clone ID).
    case flags
    /// minimal plus private size, clone ID, clone refcount, link ID, extended flags.
    case clone
    /// clone plus data/rsrc fork sizes and real device ID.
    case full
}

public struct SpikeScanOptions: Sendable {
    public var engine: SpikeEngine = .bulk
    public var workers = 1
    public var pool: SpikePool = .threads
    public var attrs: SpikeAttrSet = .clone
    public var collect = false
    public var materializeOff = true
    public var crossMounts = false
    public var realDev = false
    /// When the root is "/": allow descending into directories whose device differs but that are
    /// firmlinks into the Data volume (only matters with realDev).
    public var firmlinkException = true
    public init() {}
}

public struct SpikeLinkRec: Sendable {
    public var dev: Int32
    public var fileID: UInt64
    public var alloc: Int64
    public var linkCount: UInt32
    public var path: String
}

public struct SpikeCloneRec: Sendable {
    public var cloneID: UInt64
    public var alloc: Int64
    public var privateSize: Int64
    public var refCount: UInt32
    public var sharesAll: Bool
    public var path: String
}

/// Per-worker accumulator. Only ever touched by one worker at a time.
public final class SpikeAccumulator: @unchecked Sendable {
    public var entries = 0
    public var dirs = 0
    public var files = 0
    public var symlinks = 0
    public var others = 0
    public var allocRaw: Int64 = 0
    public var logicalRaw: Int64 = 0
    public var missingAlloc = 0
    public var datalessFiles = 0
    public var datalessDirs: [String] = []
    public var compressed = 0
    public var mayShare = 0
    public var privateAll: Int64 = 0
    public var privateLessNoShare = 0
    public var privateLessNoShareBytes: Int64 = 0
    public var links: [SpikeLinkRec] = []
    public var clones: [SpikeCloneRec] = []
    public var errors: [(path: String, errno: Int32)] = []
    public var mountPoints: [(path: String, how: String)] = []
    public var firmlinks: [String] = []
    public var nameBytes = 0
    public var slowDirs: [(seconds: Double, path: String)] = []
    public var collected: [SpikeEntry] = []
    public init() {}

    func add(_ e: SpikeEntry, collect: Bool) {
        entries += 1
        switch e.type {
        case .dir: dirs += 1
        case .file: files += 1
        case .symlink: symlinks += 1
        case .other: others += 1
        }
        if e.isFirmlink { firmlinks.append(e.path) }
        if e.type != .dir {
            if e.allocSize >= 0 { allocRaw += e.allocSize } else { missingAlloc += 1 }
            if e.logicalSize > 0 { logicalRaw += e.logicalSize }
            if e.isDataless { datalessFiles += 1 }
            if e.isCompressed { compressed += 1 }
            if e.type == .file && e.linkCount > 1 {
                links.append(SpikeLinkRec(dev: e.devID, fileID: e.fileID, alloc: max(e.allocSize, 0),
                                          linkCount: e.linkCount, path: e.path))
            }
            let shares = e.mayShare ?? (e.hasExtFlags && e.extFlags & 0x1 != 0)
            if e.privateSize >= 0 {
                privateAll += e.privateSize
                if !shares && e.type == .file && e.privateSize < e.allocSize && e.linkCount <= 1 {
                    privateLessNoShare += 1
                    privateLessNoShareBytes += e.allocSize - e.privateSize
                }
            }
            if shares {
                mayShare += 1
                clones.append(SpikeCloneRec(cloneID: e.cloneID, alloc: max(e.allocSize, 0),
                                            privateSize: e.privateSize, refCount: e.cloneRefCount,
                                            sharesAll: e.hasExtFlags && e.extFlags & 0x40 != 0, path: e.path))
            }
        } else if e.isDataless {
            datalessDirs.append(e.path)
        }
        if collect { collected.append(e) }
    }
}

public struct SpikeScanResult: Sendable {
    public var options: SpikeScanOptions
    public var root: String
    public var wallSeconds: Double = 0
    public var entries = 0
    public var dirs = 0
    public var files = 0
    public var symlinks = 0
    public var others = 0
    public var allocRaw: Int64 = 0
    public var logicalRaw: Int64 = 0
    /// Allocated size with hard links counted once per (dev, fileID), the way du counts.
    public var allocHardlinkDeduped: Int64 = 0
    /// Hard link deduped, and clone families (same clone ID) charged once.
    public var allocCloneAware: Int64 = 0
    /// Sum of private size over files that may share blocks (what trashing them all would free
    /// if no other clone survived), for comparison.
    public var clonePrivateSum: Int64 = 0
    public var missingAlloc = 0
    public var datalessFiles = 0
    public var datalessDirs: [String] = []
    public var compressed = 0
    public var mayShare = 0
    public var privateAll: Int64 = 0
    public var privateLessNoShare = 0
    public var privateLessNoShareBytes: Int64 = 0
    /// Clone-aware variant b2: like allocCloneAware, but partial clones (may share, not all
    /// shared, alone in their clone-ID family) are charged only their private size.
    public var allocCloneAwarePrivate: Int64 = 0
    public var hardLinkGroups = 0
    public var hardLinkPaths = 0
    public var hardLinkGroupsWithUnseenLinks = 0
    public var cloneFamilies = 0
    public var cloneZeroIDs = 0
    public var errors: [(path: String, errno: Int32)] = []
    public var mountPoints: [(path: String, how: String)] = []
    public var firmlinks: [String] = []
    public var collected: [SpikeEntry] = []
    public var slowDirs: [(seconds: Double, path: String)] = []
    public var links: [SpikeLinkRec] = []
    public var clones: [SpikeCloneRec] = []

    public var entriesPerSecond: Double { wallSeconds > 0 ? Double(entries) / wallSeconds : 0 }
}

/// Deterministic hard link owner rule: among the links that are visible (seen in the scan and
/// not trashed), the owner is the one whose path sorts first by UTF-8 bytes. Works over any
/// subset, needs no saved state, so trash and undo just re-run it.
public func spikeHardLinkOwner(_ paths: [String]) -> String? {
    paths.min { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
}

func spikeFinalize(_ accs: [SpikeAccumulator], options: SpikeScanOptions, root: String, wall: Double) -> SpikeScanResult {
    var r = SpikeScanResult(options: options, root: root)
    r.wallSeconds = wall
    for a in accs {
        r.entries += a.entries; r.dirs += a.dirs; r.files += a.files; r.symlinks += a.symlinks; r.others += a.others
        r.allocRaw += a.allocRaw; r.logicalRaw += a.logicalRaw; r.missingAlloc += a.missingAlloc
        r.datalessFiles += a.datalessFiles; r.datalessDirs += a.datalessDirs; r.compressed += a.compressed
        r.mayShare += a.mayShare
        r.privateAll += a.privateAll; r.privateLessNoShare += a.privateLessNoShare
        r.privateLessNoShareBytes += a.privateLessNoShareBytes
        r.errors += a.errors; r.mountPoints += a.mountPoints; r.firmlinks += a.firmlinks
        r.links += a.links; r.clones += a.clones; r.slowDirs += a.slowDirs
        if options.collect { r.collected += a.collected }
    }
    // Hard links: count each (dev, fileID) once.
    struct Key: Hashable { var dev: Int32; var id: UInt64 }
    var groups: [Key: (alloc: Int64, count: UInt32, seen: Int)] = [:]
    var extra: Int64 = 0
    for l in r.links {
        let k = Key(dev: l.dev, id: l.fileID)
        if var g = groups[k] { g.seen += 1; groups[k] = g; extra += l.alloc } else { groups[k] = (l.alloc, l.linkCount, 1) }
    }
    r.hardLinkGroups = groups.count
    r.hardLinkPaths = r.links.count
    r.hardLinkGroupsWithUnseenLinks = groups.values.filter { UInt32($0.seen) < $0.count }.count
    r.allocHardlinkDeduped = r.allocRaw - extra

    // Clone-aware: members of a family (same nonzero clone ID) share allocSize - privateSize;
    // charge that shared part once per family and every member's private part to itself.
    var families: [UInt64: (shared: Int64, members: Int, sumAlloc: Int64, sumPrivate: Int64)] = [:]
    for c in r.clones {
        r.clonePrivateSum += max(c.privateSize, 0)
        guard c.cloneID != 0 else { r.cloneZeroIDs += 1; continue }
        let shared = c.privateSize >= 0 ? c.alloc - c.privateSize : 0
        var f = families[c.cloneID] ?? (0, 0, 0, 0)
        f.shared = max(f.shared, shared); f.members += 1; f.sumAlloc += c.alloc; f.sumPrivate += max(c.privateSize, 0)
        families[c.cloneID] = f
    }
    r.cloneFamilies = families.count
    var cloneSaving: Int64 = 0
    for f in families.values where f.members > 1 {
        // Raw counted sumAlloc; clone-aware counts sumPrivate + shared once.
        cloneSaving += f.sumAlloc - (f.sumPrivate + f.shared)
    }
    r.allocCloneAware = r.allocHardlinkDeduped - cloneSaving
    var partialSaving: Int64 = 0
    for c in r.clones where c.cloneID != 0 && !c.sharesAll && c.privateSize >= 0 && (families[c.cloneID]?.members ?? 0) == 1 {
        partialSaving += c.alloc - c.privateSize
    }
    r.allocCloneAwarePrivate = r.allocCloneAware - partialSaving
    return r
}
