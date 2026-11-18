import AppKit
import Darwin
import Foundation

/// Full Disk Access as far as the probe can tell (P1-31).
public enum FullDiskAccessStatus: Sendable, Equatable {
    case granted
    /// The probe got `EPERM`.
    case notGranted
    /// The probe got something else (file missing, I/O error). Treated as not granted, but
    /// worded softly.
    case unknown

    public var isGranted: Bool { self == .granted }
}

/// Detects Full Disk Access by probing files only Full Disk Access can read, since there is
/// no API for it (P1-31): the user's TCC database first, `~/Library/Safari` second.
///
/// Opening succeeds: granted. `EPERM`: not granted. Anything else: unknown. These locations
/// are protected without a consent prompt, so the probe never shows one; the denied open is
/// what makes macOS list the app in System Settings, Privacy & Security, Full Disk Access.
public struct FullDiskAccessProbe: Sendable {
    /// Opens a path read-only and returns 0 on success or the errno.
    public typealias Opener = @Sendable (String) -> Int32

    public let paths: [String]
    let opener: Opener

    public init(paths: [String] = FullDiskAccessProbe.defaultPaths, opener: @escaping Opener = FullDiskAccessProbe.openAndClose) {
        self.paths = paths
        self.opener = opener
    }

    public static var defaultPaths: [String] {
        let home = NSHomeDirectory()
        return [home + "/Library/Application Support/com.apple.TCC/TCC.db", home + "/Library/Safari"]
    }

    /// Runs the probe (a couple of `open` calls; cheap enough for launch and every scan start).
    public func run() -> FullDiskAccessStatus {
        FullDiskAccessProbe.classify(paths.map(opener))
    }

    /// Classifies probe results in order: the first success or `EPERM` decides; when every
    /// probe fails some other way the status is unknown.
    public static func classify(_ results: [Int32]) -> FullDiskAccessStatus {
        for r in results {
            if r == 0 { return .granted }
            if r == EPERM { return .notGranted }
        }
        return .unknown
    }

    /// `open(O_RDONLY)` then `close`, retrying `EINTR`. Works for the database file and for
    /// the Safari folder (a directory can be opened read-only).
    public static let openAndClose: Opener = { path in
        for _ in 0 ..< 3 {
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            if fd >= 0 {
                close(fd)
                return 0
            }
            if errno != EINTR { return errno }
        }
        return EINTR
    }

    /// Opens System Settings at Privacy & Security, Full Disk Access.
    @MainActor
    public static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
