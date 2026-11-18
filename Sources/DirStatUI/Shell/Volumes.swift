import AppKit
import Foundation
import Observation

/// One mounted volume on the start screen (P1-44).
public struct VolumeInfo: Sendable, Equatable, Identifiable {
    public let path: String
    public let name: String
    /// Total capacity, nil when unknown (some network volumes).
    public let totalBytes: UInt64?
    /// Free space as Finder shows it ("available for important usage").
    public let availableBytes: UInt64?
    public let isNetwork: Bool
    public let isRemovable: Bool
    public let isInternal: Bool
    public let isBrowsable: Bool

    public var id: String { path }
    public var isStartup: Bool { path == "/" }

    /// Used bytes as Finder reckons them: total minus available. Nil when either is unknown.
    public var usedBytes: UInt64? {
        guard let t = totalBytes, let a = availableBytes, t > 0 else { return nil }
        return t > a ? t - a : 0
    }

    /// Used fraction for the capacity bar, nil when capacity is unknown.
    public var usedFraction: Double? {
        guard let t = totalBytes, t > 0, let u = usedBytes else { return nil }
        return min(1, Double(u) / Double(t))
    }

    public init(path: String, name: String, totalBytes: UInt64?, availableBytes: UInt64?, isNetwork: Bool,
                isRemovable: Bool, isInternal: Bool, isBrowsable: Bool) {
        self.path = path
        self.name = name
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.isNetwork = isNetwork
        self.isRemovable = isRemovable
        self.isInternal = isInternal
        self.isBrowsable = isBrowsable
    }

    /// Volumes the start screen lists: browsable, not hidden, none of the system support
    /// volumes (Preboot, VM, Recovery, Update, xarts, iSCPreboot, Hardware) (P1-44).
    public static func listable(_ all: [VolumeInfo]) -> [VolumeInfo] {
        let hiddenNames: Set<String> = ["Preboot", "VM", "Recovery", "Update", "xarts", "iSCPreboot", "Hardware"]
        let list = all.filter { v in
            guard v.isBrowsable else { return false }
            if v.path.hasPrefix("/System/Volumes/") || v.path.hasPrefix("/private/var/") { return false }
            if hiddenNames.contains(v.name) && !v.path.hasPrefix("/Volumes/") { return false }
            if v.path == "/dev" { return false }
            return true
        }
        // Startup disk first, then internal, then the rest by name.
        return list.sorted { a, b in
            if a.isStartup != b.isStartup { return a.isStartup }
            if a.isInternal != b.isInternal { return a.isInternal }
            if a.isNetwork != b.isNetwork { return !a.isNetwork }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Reads one volume's resource values.
    public static func read(_ url: URL) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeIsLocalKey,
            .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey, .volumeIsBrowsableKey,
        ]
        guard let v = try? url.resourceValues(forKeys: keys), v.volumeTotalCapacity != nil || v.volumeIsBrowsable != nil else {
            return readStatfs(url)
        }
        let total = v.volumeTotalCapacity.flatMap { $0 > 0 ? UInt64($0) : nil }
        var available: UInt64?
        if let important = v.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = UInt64(important)
        } else if let plain = v.volumeAvailableCapacity, plain >= 0, total != nil {
            available = UInt64(plain)
        }
        return VolumeInfo(
            path: url.path, name: v.volumeLocalizedName ?? v.volumeName ?? url.lastPathComponent,
            totalBytes: total, availableBytes: available, isNetwork: !(v.volumeIsLocal ?? true),
            isRemovable: (v.volumeIsRemovable ?? false) || (v.volumeIsEjectable ?? false),
            isInternal: v.volumeIsInternal ?? false, isBrowsable: v.volumeIsBrowsable ?? true)
    }

    /// Fallback when the resource values are unavailable (a share mounted by another user
    /// refuses them): name from the path, capacity from `statfs` when it answers.
    static func readStatfs(_ url: URL) -> VolumeInfo? {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else {
            return VolumeInfo(path: url.path, name: url.lastPathComponent, totalBytes: nil, availableBytes: nil,
                              isNetwork: true, isRemovable: false, isInternal: false, isBrowsable: true)
        }
        let bsize = UInt64(fs.f_bsize)
        let total = UInt64(fs.f_blocks) * bsize
        return VolumeInfo(
            path: url.path, name: url.lastPathComponent, totalBytes: total > 0 ? total : nil,
            availableBytes: total > 0 ? UInt64(fs.f_bavail) * bsize : nil,
            isNetwork: fs.f_flags & UInt32(MNT_LOCAL) == 0, isRemovable: false, isInternal: false,
            isBrowsable: fs.f_flags & UInt32(MNT_DONTBROWSE) == 0)
    }

    /// The mounted volume whose mount point is exactly `path`, if any.
    public static func mountedVolume(at path: String) -> VolumeInfo? {
        guard isMountPoint(path) else { return nil }
        return read(URL(fileURLWithPath: path, isDirectory: true))
    }

    /// True when `path` is the mount point of its file system.
    public static func isMountPoint(_ path: String) -> Bool {
        mountPoint(of: path) == path
    }

    /// The mount point of the file system holding `path`.
    public static func mountPoint(of path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        return withUnsafeBytes(of: fs.f_mntonname) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

/// The live volume list for the start screen. Updates on mount, unmount and rename (P1-44),
/// and tells `AppState` about mount changes so it can notice the scanned volume going away
/// and coming back (P1-43).
@MainActor
@Observable
public final class VolumeMonitor {
    public private(set) var volumes: [VolumeInfo] = []
    /// Called after every mount, unmount or rename, once the list is refreshed.
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    public init() {}

    public func start() {
        guard observers.isEmpty else { return }
        refresh()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onChange?()
                    self?.refreshInBackground()
                }
            })
        }
    }

    /// Reads the list synchronously (launch).
    public func refresh() {
        volumes = VolumeMonitor.readAll()
    }

    /// Reads the list off the main thread: a network volume can be slow to answer.
    public func refreshInBackground() {
        Task.detached(priority: .userInitiated) { [weak self] in
            let list = VolumeMonitor.readAll()
            await MainActor.run { self?.volumes = list }
        }
    }

    nonisolated static func readAll() -> [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                         options: [.skipHiddenVolumes]) ?? []
        return VolumeInfo.listable(urls.compactMap(VolumeInfo.read))
    }
}
