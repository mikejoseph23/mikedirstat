import Darwin
import Foundation

/// Why a scan could not start.
public enum ScanRootError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Nothing at the path (or a dangling symlink).
    case missing(String)
    /// A file was chosen as the root (P1-51).
    case notADirectory(String)
    /// The root folder itself cannot be opened (`EPERM`, `EACCES`, ...).
    case inaccessible(String, errno: Int32)

    public var description: String {
        switch self {
        case .missing(let p): return "No folder at \(p)"
        case .notADirectory(let p): return "Not a folder: \(p)"
        case .inaccessible(let p, let e): return "Cannot open \(p): \(String(cString: strerror(e)))"
        }
    }
}

/// A resolved scan root (P1-51). A symlink root is resolved once and the resolved path is
/// recorded; nothing below it is ever followed. A package is scanned like a folder.
public struct ScanRoot: Sendable {
    /// The path the caller asked for.
    public let requestedPath: String
    /// The resolved path, used for the root node and every path in the tree.
    public let path: String
    /// True when `requestedPath` itself is a symlink.
    public let wasSymlink: Bool
    public let isPackage: Bool
    public let device: Int32
    /// File system type name (`apfs`, `exfat`, `smbfs`, ...).
    public let fileSystemType: String
    public let isLocal: Bool
    /// Block size for the logical-size fallback (P1-38).
    public let blockSize: UInt64
    public let isAPFS: Bool

    /// Resolves and validates a root without opening it for the scan.
    public static func resolve(_ requested: String) throws -> ScanRoot {
        var lst = stat()
        guard lstat(requested, &lst) == 0 else {
            // Only "nothing there" is missing; EACCES, EPERM, EIO, ... mean it exists but refuses us.
            let e = errno
            throw e == ENOENT || e == ENOTDIR ? ScanRootError.missing(requested) : ScanRootError.inaccessible(requested, errno: e)
        }
        guard let real = realpath(requested, nil) else {
            throw errno == ENOENT ? ScanRootError.missing(requested) : ScanRootError.inaccessible(requested, errno: errno)
        }
        let resolved = String(cString: real)
        free(real)
        var st = stat()
        guard stat(resolved, &st) == 0 else {
            let e = errno
            throw e == ENOENT || e == ENOTDIR ? ScanRootError.missing(requested) : ScanRootError.inaccessible(requested, errno: e)
        }
        guard st.st_mode & S_IFMT == S_IFDIR else { throw ScanRootError.notADirectory(requested) }
        var fs = statfs()
        let haveFS = statfs(resolved, &fs) == 0
        let typeName = haveFS ? withUnsafeBytes(of: fs.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        } : ""
        let wasLink = lst.st_mode & S_IFMT == S_IFLNK
        return ScanRoot(
            requestedPath: requested, path: resolved, wasSymlink: wasLink,
            isPackage: Packages.isPackageName(Array(FileTree.lastComponent(of: resolved).utf8)),
            device: st.st_dev, fileSystemType: typeName, isLocal: haveFS ? (fs.f_flags & UInt32(MNT_LOCAL) != 0) : true,
            blockSize: haveFS && fs.f_bsize > 0 ? UInt64(fs.f_bsize) : 4096, isAPFS: typeName == "apfs")
    }
}

/// Package folders, by extension. Scanned like any folder; only flagged (P1-51).
enum Packages {
    static let extensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "kext", "xpc", "prefpane", "qlgenerator", "mdimporter",
        "saver", "component", "vst", "vst3", "au", "driver", "dext", "systemextension", "pkg", "mpkg", "rtfd",
        "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx",
        "band", "xcodeproj", "xcworkspace", "playground", "xcarchive", "docset", "key", "pages", "numbers",
        "scptd", "wdgt", "theater", "lpdf", "sparsebundle", "photosmigrator", "aplibrary", "migratedphotolibrary",
    ]

    static func isPackageName(_ name: [UInt8]) -> Bool {
        name.withUnsafeBytes { isPackageName($0) }
    }

    static func isPackageName(_ name: UnsafeRawBufferPointer) -> Bool {
        guard let e = ExtensionRule.extensionOf(nameBytes: name) else { return false }
        return extensions.contains(e)
    }
}
