import DirStatCore
import Foundation

/// Why loaded results are partial (P1-08, P1-41).
public enum PartialReason: Sendable, Equatable {
    /// The user pressed Stop.
    case stopped
    /// The root's volume was ejected or dropped off the network mid-scan.
    case volumeDisconnected
    /// The root folder was deleted or moved away mid-scan.
    case rootVanished

    init?(_ reason: ScanEndReason) {
        switch reason {
        case .completed: return nil
        case .stopped: self = .stopped
        case .volumeDisconnected: self = .volumeDisconnected
        case .rootVanished: self = .rootVanished
        }
    }

    /// The persistent banner text.
    public var bannerText: String {
        switch self {
        case .stopped:
            return String(localized: "Scan stopped early. Marked sizes are lower bounds.", bundle: .l10n,
                          comment: "Banner over partial results after the user pressed Stop.")
        case .volumeDisconnected:
            return String(localized: "Volume was disconnected. Marked sizes are lower bounds.", bundle: .l10n,
                          comment: "Banner over partial results after the scanned volume went away mid-scan.")
        case .rootVanished:
            return String(localized: "The scanned folder was moved or deleted. Marked sizes are lower bounds.", bundle: .l10n,
                          comment: "Banner over partial results after the scanned folder vanished mid-scan.")
        }
    }
}

/// Loaded results: complete, or partial with a reason.
public enum Completeness: Sendable, Equatable {
    case complete
    case partial(PartialReason)

    public var isPartial: Bool { self != .complete }
}

/// A scan that has nothing to show (non-modal message, no partial results).
public enum ScanFailure: Sendable, Equatable {
    /// Nothing exists at the chosen path.
    case rootMissing(String)
    /// A file was chosen or dropped (P1-51).
    case notAFolder(String)
    /// The root folder itself could not be opened or listed.
    case cannotRead(String, errno: Int32)
    /// The root is on a network share another macOS user mounted; only they can read it.
    case otherUsersMount(String, OtherUsersMount)
    /// The root was listed but holds nothing.
    case empty(String)

    public var title: String {
        switch self {
        case .rootMissing:
            return String(localized: "That folder no longer exists", bundle: .l10n,
                          comment: "Title of the message shown instead of results when the chosen folder is missing.")
        case .notAFolder:
            return String(localized: "Drop a folder or volume", bundle: .l10n,
                          comment: "Title of the message shown when a file was dropped or chosen instead of a folder.")
        case .cannotRead:
            return String(localized: "MikeDirStat can't read this folder", bundle: .l10n,
                          comment: "Title of the message shown when the chosen folder could not be opened.")
        case .otherUsersMount:
            return String(localized: "Another user mounted this share", bundle: .l10n,
                          comment: "Title of the message shown when the chosen network share was mounted by another macOS user.")
        case .empty:
            return String(localized: "This folder is empty", bundle: .l10n,
                          comment: "Title of the message shown when the chosen folder holds nothing.")
        }
    }

    public var detail: String {
        switch self {
        case .rootMissing(let p):
            return String(localized: "Nothing was found at \(p). It may have been moved, renamed or ejected.", bundle: .l10n,
                          comment: "Message when the chosen folder is missing. %@ is its path.")
        case .notAFolder(let p):
            let name = (p as NSString).lastPathComponent
            return String(localized: "\(name) is a file. Choose a folder or a volume to scan.", bundle: .l10n,
                          comment: "Message when a file was dropped or chosen. %@ is the file name.")
        case .cannotRead(let p, let e):
            if e == EPERM {
                return String(localized: "macOS is protecting \(p). Grant Full Disk Access in System Settings, then try again.",
                              bundle: .l10n, comment: "Message when macOS privacy protection refused the chosen folder. %@ is its path.")
            }
            if e == EACCES {
                return String(localized: "\(p) belongs to another user or the system.", bundle: .l10n,
                              comment: "Message when POSIX permissions refused the chosen folder. %@ is its path.")
            }
            let reason = String(cString: strerror(e))
            return String(localized: "\(p) could not be opened (\(reason)).", bundle: .l10n,
                          comment: "Message when the chosen folder could not be opened. First %@ is its path, second the system's error text.")
        case .otherUsersMount(_, let m):
            if let owner = m.ownerName {
                return String(localized: "\(m.volumeName) was mounted by the macOS user \(owner), and macOS lets only that user read it. Eject it in their account or connect to it from this one, then try again.",
                              bundle: .l10n, comment: "Message for a network share another user mounted. First %@ is the volume name, second that user's account name.")
            }
            return String(localized: "\(m.volumeName) was mounted by another macOS user, and macOS lets only that user read it. Eject it in their account or connect to it from this one, then try again.",
                          bundle: .l10n, comment: "Message for a network share another user mounted. %@ is the volume name.")
        case .empty(let p):
            return String(localized: "\(p) has no files or folders to show.", bundle: .l10n,
                          comment: "Message when the chosen folder is empty. %@ is its path.")
        }
    }

    public var path: String {
        switch self {
        case .rootMissing(let p), .notAFolder(let p), .cannotRead(let p, _), .otherUsersMount(let p, _), .empty(let p):
            return p
        }
    }

    /// The root could not be read: a share another user mounted gets its own message.
    static func unreadable(_ path: String, errno e: Int32) -> ScanFailure {
        if e == EACCES, let m = OtherUsersMount.containing(path) { return .otherUsersMount(path, m) }
        return .cannotRead(path, errno: e)
    }

    init(_ error: ScanRootError) {
        switch error {
        case .missing(let p):
            // `ScanRoot.resolve` reports any failed `lstat` as missing; a root that exists but
            // refuses `lstat` (a share mounted by another user) is unreadable, not missing.
            var st = stat()
            if lstat(p, &st) != 0, errno != ENOENT, errno != ENOTDIR {
                self = .unreadable(p, errno: errno)
            } else {
                self = .rootMissing(p)
            }
        case .notADirectory(let p): self = .notAFolder(p)
        case .inaccessible(let p, let e): self = e == ENOENT ? .rootMissing(p) : .unreadable(p, errno: e)
        }
    }
}

/// The shell's scan state (`AppState.state`).
///
/// ```
/// idle ──start──▶ scanning ──ended──▶ finalizing ──finalized──▶ loaded(complete | partial)
///   ▲                │  stop before any folder was listed            │
///   └────────────────┘                                               │
/// failed ◀── start failed (nothing loaded) / finalized with nothing to show
/// loaded ──start──▶ scanning (old tree discarded only now)
/// ```
public enum ScanState: Sendable, Equatable {
    /// Nothing scanned: the start screen.
    case idle
    /// Workers are running; the tree fills in live.
    case scanning
    /// The scan ended; hard link owners, `sizeOrder`, extension stats and the palette are
    /// being built. The tree stays readable; nothing may mutate it (P2-09).
    case finalizing
    /// Results are on screen.
    case loaded(Completeness)
    /// Nothing to show, with a non-modal message.
    case failed(ScanFailure)

    public var isScanning: Bool { self == .scanning }
    public var isFinalizing: Bool { self == .finalizing }
    /// Scanning or finalizing: the tree is live, the treemap pane shows progress.
    public var isBusy: Bool { self == .scanning || self == .finalizing }
    public var isLoaded: Bool { if case .loaded = self { return true } else { return false } }
    /// True when the window shows results (a tree exists): scanning, finalizing or loaded.
    public var hasTree: Bool { isBusy || isLoaded }

    public var completeness: Completeness? { if case .loaded(let c) = self { return c } else { return nil } }
    public var failure: ScanFailure? { if case .failed(let f) = self { return f } else { return nil } }
}

/// Events that move the state machine.
public enum ScanEvent: Sendable, Equatable {
    /// A new scan started (its root opened).
    case started
    /// A scan could not start (missing root, a file, unopenable root).
    case startFailed(ScanFailure)
    /// The user stopped the scan. `listedAny` is false when not even the root was listed.
    case stopRequested(listedAny: Bool)
    /// The scanner ended on its own (completed, volume gone, root vanished).
    case ended
    /// Finalize finished.
    case finalized(endReason: ScanEndReason, nothingToShow: ScanFailure?)
}

/// The pure transition function behind `AppState` (P1-08, P1-09, P1-41, P2-09).
public enum ScanStateMachine {
    /// The next state, or nil when the event is not legal in `state` (it is then ignored).
    public static func next(_ state: ScanState, _ event: ScanEvent) -> ScanState? {
        switch (state, event) {
        case (_, .started):
            return .scanning
        case (.scanning, .startFailed), (.finalizing, .startFailed):
            // A start never fails mid-scan: the root is opened before the old scan is discarded.
            return nil
        case (.loaded, .startFailed):
            // Results stay on screen; the failure is shown on the start overlay instead.
            return state
        case (_, .startFailed(let f)):
            return .failed(f)
        case (.scanning, .stopRequested(let listedAny)):
            return listedAny ? .finalizing : .idle
        case (.scanning, .ended):
            return .finalizing
        case (.finalizing, .finalized(let reason, let nothing)):
            if let f = nothing { return .failed(f) }
            if let p = PartialReason(reason) { return .loaded(.partial(p)) }
            return .loaded(.complete)
        default:
            return nil
        }
    }
}
