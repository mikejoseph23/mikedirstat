import DirStatCore
import Foundation

/// The shell's copy of a `ScanProgress` sample, taken on the progress timer.
public struct ProgressSnapshot: Sendable, Equatable {
    public var items = 0
    public var bytes: UInt64 = 0
    public var directories = 0
    public var inaccessiblePrivacy = 0
    public var inaccessiblePermissions = 0
    public var inaccessibleOther = 0
    public var changedDuringScan = 0
    public var nodesMerged = 0
    /// Absolute path a worker is listing right now.
    public var currentPath = ""
    public var elapsed: Double = 0

    public init() {}

    public init(_ p: ScanProgress) {
        items = p.items
        bytes = p.bytes
        directories = p.directories
        inaccessiblePrivacy = p.inaccessiblePrivacy
        inaccessiblePermissions = p.inaccessiblePermissions
        inaccessibleOther = p.inaccessibleOther
        changedDuringScan = p.changedDuringScan
        nodesMerged = p.nodesMerged
        currentPath = p.currentPath
        elapsed = p.elapsed
    }
}

/// The determinate progress fraction for a volume-root scan (P1-07): bytes scanned over the
/// volume's used bytes, clamped to 99% until finalize. Folder scans (no used figure) stay
/// indeterminate (nil).
public enum ProgressFraction {
    public static let clamp = 0.99

    public static func fraction(bytesScanned: UInt64, volumeUsedBytes: UInt64?) -> Double? {
        guard let used = volumeUsedBytes, used > 0 else { return nil }
        return min(Double(bytesScanned) / Double(used), clamp)
    }
}

/// Notices a scan whose counters have not moved for a while (P1-42): a dead mount or a
/// macOS consent prompt blocking a worker.
public struct StallWatchdog: Sendable, Equatable {
    /// Seconds without movement before the scan counts as stalled.
    public static let threshold: TimeInterval = 10

    struct Signature: Sendable, Equatable {
        var items: Int
        var bytes: UInt64
        var directories: Int
        var errors: Int
        var nodes: Int
    }

    private var last: Signature?
    private var lastChange: TimeInterval = 0
    public private(set) var isStalled = false

    public init() {}

    /// Feeds one progress sample taken at `now` (seconds, any monotonic clock). Returns true
    /// when the stalled state changed.
    @discardableResult
    public mutating func observe(_ p: ProgressSnapshot, now: TimeInterval) -> Bool {
        let sig = Signature(items: p.items, bytes: p.bytes, directories: p.directories,
                            errors: p.inaccessiblePrivacy + p.inaccessiblePermissions + p.inaccessibleOther,
                            nodes: p.nodesMerged)
        let was = isStalled
        if sig != last {
            last = sig
            lastChange = now
            isStalled = false
        } else {
            isStalled = now - lastChange >= StallWatchdog.threshold
        }
        return was != isStalled
    }
}
