import Foundation

/// A network share another macOS user mounted. macOS lets only the mounting user read an SMB
/// or NFS mount, so scanning it from this account fails with `EACCES` even though it shows up
/// in the volume list.
public struct OtherUsersMount: Sendable, Equatable {
    public var mountPoint: String
    /// The mounting user's short name, nil when the uid has no account here.
    public var ownerName: String?

    public var volumeName: String { (mountPoint as NSString).lastPathComponent }

    /// One row of the mount table.
    struct Record: Sendable, Equatable {
        var mountPoint: String
        var ownerUID: uid_t
        var isLocal: Bool
    }

    /// The network mount holding `path` when another user mounted it. Reads the mount table,
    /// which (unlike `statfs` on the path) answers even when the mount refuses this user.
    static func containing(_ path: String) -> OtherUsersMount? {
        guard let r = record(containing: path, in: mountTable(), me: getuid()) else { return nil }
        return OtherUsersMount(mountPoint: r.mountPoint, ownerName: userName(r.ownerUID))
    }

    /// The deepest mount holding `path`, if it is a network mount owned by someone other than `me`.
    static func record(containing path: String, in mounts: [Record], me: uid_t) -> Record? {
        let holder = mounts
            .filter { $0.mountPoint == "/" || path == $0.mountPoint || path.hasPrefix($0.mountPoint + "/") }
            .max { $0.mountPoint.count < $1.mountPoint.count }
        guard let m = holder, !m.isLocal, m.ownerUID != me else { return nil }
        return m
    }

    static func mountTable() -> [Record] {
        var buf: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&buf, MNT_NOWAIT)
        guard n > 0, let buf else { return [] }
        return (0..<Int(n)).map { i in
            let fs = buf[i]
            let onName = withUnsafeBytes(of: fs.f_mntonname) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return Record(mountPoint: onName, ownerUID: fs.f_owner, isLocal: fs.f_flags & UInt32(MNT_LOCAL) != 0)
        }
    }

    private static func userName(_ uid: uid_t) -> String? {
        guard let pw = getpwuid(uid), let name = pw.pointee.pw_name else { return nil }
        return String(cString: name)
    }
}
