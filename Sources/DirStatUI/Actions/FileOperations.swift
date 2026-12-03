import Darwin
import Foundation

/// Result of moving one item to the Trash.
public enum TrashOutcome: Sendable, Equatable {
    /// Trashed; the item's URL in the Trash.
    case trashed(URL)
    /// Nothing at the path any more.
    case missing
    /// Something is there, but a folder became a file or the other way round (P1-29).
    case kindChanged(nowFolder: Bool)
    /// The volume has no Trash (common on network shares, P1-24).
    case noTrash
    /// Any other failure (permissions, locked file): the system's message.
    case failed(String)
}

/// Result of putting one item back from the Trash (Undo, P1-21, P2-05).
public enum RestoreOutcome: Sendable, Equatable {
    case restored
    /// Not in the Trash any more, but an item of the same kind is back at the original path
    /// (Finder's Put Back was used): treated as restored.
    case alreadyBack
    case occupied
    case parentGone
    case volumeGone
    case notInTrash
    case failed(String)
}

/// The disk side of the actions. Every call is synchronous and runs on the actions' serial
/// background queue (P1-30, P2-06); the model is updated on the main actor on completion.
/// Injectable so tests can simulate volumes without a Trash and other failures.
public protocol FileOperating: Sendable {
    func trash(path: String, isDirectory: Bool) -> TrashOutcome
    func restore(trashPath: String, originalPath: String, isDirectory: Bool, volumeMountPoint: String?) -> RestoreOutcome
}

/// The real operations: `NSFileCoordinator` around `FileManager.trashItem` (which records
/// Finder's Put Back location, P1-25) and an exclusive rename back (never overwrites).
public struct SystemFileOperations: FileOperating {
    public init() {}

    /// The failure text when nothing more specific is known (shown in the Trash and Undo notes).
    static let genericFailure = String(localized: "The operation could not be completed.", bundle: .l10n,
                                       comment: "Error text when a Move to Trash or Undo failed for an unknown reason.")

    /// What `lstat` says is at `path`: nil when nothing is there, else whether it is a folder.
    /// A symlink is a link (not a folder), whatever it points to.
    static func kind(at path: String) -> Bool? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT == S_IFDIR
    }

    public func trash(path: String, isDirectory: Bool) -> TrashOutcome {
        // Right before trashing: the item must still exist and still be the same kind. File IDs
        // are not compared, because a normal atomic save replaces them (P1-29).
        guard let isDir = SystemFileOperations.kind(at: path) else { return .missing }
        guard isDir == isDirectory else { return .kindChanged(nowFolder: isDir) }
        let url = URL(fileURLWithPath: path, isDirectory: isDir)
        var outcome: TrashOutcome = .failed(SystemFileOperations.genericFailure)
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { _ in
            do {
                var result: NSURL?
                // The path the user chose, never a resolved one: a symlink is trashed as the
                // link itself (P1-29).
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let r = result as URL? {
                    outcome = .trashed(r)
                } else {
                    outcome = .failed(String(localized: "The Trash did not report where the item went.", bundle: .l10n,
                                             comment: "Error after Move to Trash when the system did not say where the item went."))
                }
            } catch {
                outcome = SystemFileOperations.classify(error, path: path)
            }
        }
        if let coordError { return SystemFileOperations.classify(coordError, path: path) }
        return outcome
    }

    static func classify(_ error: Error, path: String) -> TrashOutcome {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFeatureUnsupportedError: return .noTrash
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return kind(at: path) == nil ? .missing : .failed(ns.localizedDescription)
            default: break
            }
        }
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError, under.domain == NSPOSIXErrorDomain,
           under.code == Int(ENOTSUP) || under.code == Int(EXDEV) {
            return .noTrash
        }
        return .failed(ns.localizedDescription)
    }

    public func restore(trashPath: String, originalPath: String, isDirectory: Bool, volumeMountPoint: String?) -> RestoreOutcome {
        guard ActionRules.isVolumeMounted(volumeMountPoint) else { return .volumeGone }
        guard SystemFileOperations.kind(at: trashPath) != nil else {
            // Put Back from Finder (P2-05): the same kind is back where it was.
            if SystemFileOperations.kind(at: originalPath) == isDirectory { return .alreadyBack }
            return .notInTrash
        }
        if SystemFileOperations.kind(at: originalPath) != nil { return .occupied }
        let parent = (originalPath as NSString).deletingLastPathComponent
        guard SystemFileOperations.kind(at: parent) == true else { return .parentGone }

        let src = URL(fileURLWithPath: trashPath)
        let dst = URL(fileURLWithPath: originalPath)
        var outcome: RestoreOutcome = .failed(SystemFileOperations.genericFailure)
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: src, options: .forMoving,
                                                         writingItemAt: dst, options: .forReplacing,
                                                         error: &coordError) { _, _ in
            // Exclusive rename: fails with EEXIST instead of replacing anything.
            if renamex_np(trashPath, originalPath, UInt32(RENAME_EXCL)) == 0 {
                outcome = .restored
            } else {
                let e = errno
                switch e {
                case EEXIST, ENOTEMPTY: outcome = .occupied
                case ENOENT: outcome = SystemFileOperations.kind(at: trashPath) == nil ? .notInTrash : .parentGone
                default: outcome = .failed(String(cString: strerror(e)) + ".")
                }
            }
        }
        if let coordError { return .failed(coordError.localizedDescription) }
        return outcome
    }
}
