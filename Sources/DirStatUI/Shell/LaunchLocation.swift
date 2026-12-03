import AppKit
import Foundation

/// The launch check for a copy run straight from the DMG (P1-37). A Full Disk Access grant made
/// to a copy on a read-only volume, or to a translocated copy (Gatekeeper runs a quarantined app
/// from a random read-only path under `AppTranslocation`), does not stick, which looks like the
/// app forgetting its permission. So the app asks once to be moved to Applications first.
public enum LaunchLocation {
    public enum Choice: Sendable, Equatable {
        case quit
        case continueAnyway
    }

    public static let alertTitle = String(
        localized: "Move MikeDirStat to Applications before granting Full Disk Access", bundle: .l10n,
        comment: "Launch alert title when the app runs from a disk image or another read-only location.")
    public static let alertDetail = String(localized: """
        MikeDirStat is running from a disk image or another read-only location. macOS forgets \
        a Full Disk Access grant made to a copy running from there. Quit, drag MikeDirStat to \
        the Applications folder, and open it from there.
        """, bundle: .l10n, comment: "Launch alert text when the app runs from a disk image or another read-only location.")

    /// True when the bundle at `bundlePath` should be moved before access is granted.
    public static func needsMove(bundlePath: String, isOnReadOnlyVolume: Bool) -> Bool {
        isOnReadOnlyVolume || bundlePath.contains("/AppTranslocation/")
    }

    /// The check for the running app. Only an `.app` bundle is checked, so tests and the CLI
    /// harness never see the alert.
    public static func currentBundleNeedsMove() -> Bool {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else { return false }
        return needsMove(bundlePath: url.path, isOnReadOnlyVolume: isOnReadOnlyVolume(url.path))
    }

    /// `statfs` says the file system holding `path` is mounted read-only.
    public static func isOnReadOnlyVolume(_ path: String) -> Bool {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return false }
        return fs.f_flags & UInt32(MNT_RDONLY) != 0
    }

    /// The alert, app-modal: Quit (default) and Continue Anyway.
    @MainActor
    public static func runAlert() -> Choice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = alertTitle
        alert.informativeText = alertDetail
        alert.addButton(withTitle: String(localized: "Quit", bundle: .l10n,
                                          comment: "Button in the launch alert asking to move the app to Applications: quits the app."))
        alert.addButton(withTitle: String(localized: "Continue Anyway", bundle: .l10n,
                                          comment: "Button in the launch alert asking to move the app to Applications: keeps running from where it is."))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? .quit : .continueAnyway
    }
}
