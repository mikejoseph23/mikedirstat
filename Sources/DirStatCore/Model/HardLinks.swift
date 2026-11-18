/// One hard link group: every link of one inode seen in the scan (P1-28, P2-10).
public struct HardLinkGroup: Sendable {
    public let device: Int32
    public let fileID: UInt64
    /// Allocated bytes of the inode (the same for every link).
    public let allocated: UInt64
    public let logical: UInt64
    /// The inode's link count as reported by the file system.
    public let linkCount: UInt32
    /// Every link seen in this scan, tombstoned or not, in merge order.
    public internal(set) var links: [NodeID]
    /// The link that carries the bytes. Settled by the owner rule at finalize and after every
    /// detach or reattach; provisional (first seen) while scanning.
    public internal(set) var owner: NodeID

    /// True when the file system reports more links than this scan saw (links outside the
    /// scan root, or a partial scan).
    public var hasUnseenLinks: Bool { Int(linkCount) > links.count }
}

/// What the store knows about a hard-linked file, for the UI and for trash messages.
public struct HardLinkInfo: Sendable {
    public let groupIndex: Int
    public let owner: NodeID
    public let isOwner: Bool
    public let allocated: UInt64
    public let linkCount: UInt32
    public let seenLinks: Int
    /// Seen links that are not tombstoned.
    public let visibleLinks: Int
    public var hasUnseenLinks: Bool { Int(linkCount) > seenLinks }
}

/// The hard link group table. It outlives the scan: detach and reattach re-run the owner rule.
///
/// Key: (device ID, file ID), for regular files with a link count above 1. The allocated size
/// is part of the key as a collision guard: when the root is `/`, the system and Data volumes
/// report the same logical device, so two different inodes could share a file ID.
public struct HardLinkTable: Sendable {
    struct Key: Hashable {
        var device: Int32
        var fileID: UInt64
        var allocated: UInt64
    }

    public internal(set) var groups: [HardLinkGroup] = []
    var index: [Key: Int32] = [:]
    var groupOfNode: [NodeID: Int32] = [:]

    public var count: Int { groups.count }
    public var groupsWithUnseenLinks: Int { groups.reduce(0) { $0 + ($1.hasUnseenLinks ? 1 : 0) } }

    public func group(of node: NodeID) -> Int? {
        groupOfNode[node].map(Int.init)
    }

    /// Adds a link; returns true when it is the first link of its group (the provisional owner).
    mutating func add(node: NodeID, device: Int32, fileID: UInt64, allocated: UInt64, logical: UInt64, linkCount: UInt32) -> Bool {
        let key = Key(device: device, fileID: fileID, allocated: allocated)
        if let g = index[key] {
            groups[Int(g)].links.append(node)
            groupOfNode[node] = g
            return false
        }
        let g = Int32(groups.count)
        groups.append(HardLinkGroup(device: device, fileID: fileID, allocated: allocated, logical: logical,
                                    linkCount: linkCount, links: [node], owner: node))
        index[key] = g
        groupOfNode[node] = g
        return true
    }
}

/// The deterministic owner rule (architecture decisions, "Hard links"): among the visible links
/// (seen in this scan and not tombstoned), the owner is the one whose full path is smallest by
/// plain UTF-8 byte comparison. It needs no saved state, does not depend on scan order or worker
/// count, and works over any subset, so trash and undo simply re-run it.
public enum HardLinkOwnerRule {
    /// Index of the owner among `paths`, or nil when `paths` is empty.
    public static func owner<P: Collection>(amongPaths paths: [P]) -> Int? where P.Element == UInt8 {
        guard !paths.isEmpty else { return nil }
        var best = 0
        for i in 1 ..< paths.count where paths[i].lexicographicallyPrecedes(paths[best]) { best = i }
        return best
    }

    public static func owner(amongPaths paths: [String]) -> Int? {
        owner(amongPaths: paths.map { Array($0.utf8) })
    }
}
