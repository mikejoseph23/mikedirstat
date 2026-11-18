import Darwin

/// Node identifier. Assigned when the node is appended and never changed afterwards (P1-01).
public typealias NodeID = UInt32

/// Per-node flags, stored in a 16-bit column. All 16 bits are in use.
public struct NodeFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let directory = NodeFlags(rawValue: 1 << 0)
    /// A symbolic link. Recorded, never followed.
    public static let symlink = NodeFlags(rawValue: 1 << 1)
    /// A regular file with more than one hard link (member of a `HardLinkGroup`).
    public static let hardLink = NodeFlags(rawValue: 1 << 2)
    /// The hard link that carries the group's bytes. Other links have a counted size of zero.
    public static let hardLinkOwner = NodeFlags(rawValue: 1 << 3)
    /// APFS clone: `EF_MAY_SHARE_BLOCKS` or `EF_SHARES_ALL_BLOCKS` (clone policy a: plain allocated size).
    public static let clone = NodeFlags(rawValue: 1 << 4)
    /// Cloud-only (dataless). A dataless folder is never listed: zero size, not expandable.
    public static let dataless = NodeFlags(rawValue: 1 << 5)
    /// A folder that could not be opened or listed. Cause: `FileTree.inaccessibleCause(_:)`.
    public static let inaccessible = NodeFlags(rawValue: 1 << 6)
    /// A package folder (`.app`, `.bundle`, ...), scanned like any folder.
    public static let package = NodeFlags(rawValue: 1 << 7)
    /// Another volume mounted inside the scan root. Never entered: zero size, not expandable.
    public static let mountPoint = NodeFlags(rawValue: 1 << 8)
    /// The scan ended before this folder was listed (P1-08). Its size is a lower bound.
    public static let incomplete = NodeFlags(rawValue: 1 << 9)
    /// Some descendant is `incomplete`.
    public static let containsIncomplete = NodeFlags(rawValue: 1 << 10)
    /// Detached (soft deleted, or vanished during the scan). The node and its subtree are
    /// invisible to every consumer; descendants are not flagged individually (P2-04).
    public static let tombstone = NodeFlags(rawValue: 1 << 11)
    /// Directory state: the listing was merged and the children block exists.
    public static let listed = NodeFlags(rawValue: 1 << 12)
    /// Directory state: listed, and every descendant folder is listed too.
    public static let complete = NodeFlags(rawValue: 1 << 13)
    /// The allocated size was missing and was estimated from the logical size (P1-38).
    public static let sizeApproximate = NodeFlags(rawValue: 1 << 14)
    /// Not a regular file, folder or symlink (FIFO, socket, device).
    public static let special = NodeFlags(rawValue: 1 << 15)
}

/// Directory state (P1-03). A folder never appears with only some of its children.
public enum DirectoryState: Sendable, Equatable {
    /// Found in its parent's listing, not listed itself yet.
    case pending
    /// Children are known; some descendant folders are still pending.
    case listed
    /// The folder and every folder below it are listed.
    case complete
}

/// Why a folder is inaccessible (P1-33).
public enum InaccessibleCause: Sendable, Equatable {
    /// `EPERM`: privacy protection (no Full Disk Access) or SIP.
    case privacy
    /// `EACCES`: POSIX permissions (another user's or the system's folder).
    case permissions
    /// Any other errno at open or listing (I/O error, name too long, ...).
    case other(Int32)

    public init(errno e: Int32) {
        switch e {
        case EPERM: self = .privacy
        case EACCES: self = .permissions
        default: self = .other(e)
        }
    }
}
