import DirStatCore
import Foundation

/// Everything one tree row shows, computed from the store without AppKit, so it is cheap to
/// rebuild for a changed row and easy to test. The cell views only lay this out.
struct TreeRowContent: Equatable {
    enum IconKind: Equatable {
        case folder
        /// A package (`.app`, `.bundle`, ...): the item's own icon.
        case package
        /// A regular file: the icon for its extension (extension ID).
        case file(UInt16)
        case symlink
        /// FIFO, socket, device.
        case special
        /// Another volume mounted inside the scan root.
        case volume
    }

    /// A small glyph after the name.
    enum Glyph: Equatable {
        case hardLink
        case lock
        /// The treemap is zoomed to this folder (P1-15).
        case zoomRoot
    }

    /// A badge beside the size.
    enum SizeBadge: Equatable {
        case none
        /// Not fully scanned: the size is a lower bound (P1-08). Half-circle.
        case lowerBound
        /// Cloud-only (dataless): zero bytes on this Mac (P1-46, P1-47).
        case cloud
    }

    var name: String
    var icon: IconKind
    /// A short grey note after the name ("Other volume, not scanned").
    var note: String?
    var glyphs: [Glyph]
    var nameTooltip: String?

    var sizeText: String
    /// Greyed: a hard link that is not its group's owner (counted elsewhere).
    var sizeDimmed: Bool
    var sizeBadge: SizeBadge
    /// Nil when there is nothing to say (the logical-size tooltip is off and no note applies).
    var sizeTooltip: String?
    /// The folder is still being scanned (pending, or listed with pending descendants, P1-03).
    var showsSpinner: Bool

    /// Share of the parent's counted size, 0...1, or nil when there is nothing to show.
    var fraction: Double?
    var percentText: String

    var itemsText: String
    /// What VoiceOver reads for the Items cell ("12 items"), empty when the cell is.
    var itemsSpoken: String
    var modifiedText: String

    /// What VoiceOver reads for the Name cell: the name, its kind and every note the row shows
    /// as an icon, glyph or grey text ("Photos, folder, needs Full Disk Access").
    var accessibilityName: String
    /// What VoiceOver reads for the Size cell, badges included ("1.20 GB, lower bound, not fully scanned").
    var accessibilitySize: String
}

/// Inputs that apply to every row.
struct TreeRowContext {
    var formatter: SizeFormatter
    /// A scan is running: unfinished folders show a spinner.
    var isScanning: Bool
    var zoomRoot: NodeID
    var fullDiskAccess: FullDiskAccessStatus
    /// The Size tooltip lists the on-disk and logical sizes (Settings).
    var showsLogicalSize: Bool

    init(formatter: SizeFormatter = SizeFormatter(), isScanning: Bool = false, zoomRoot: NodeID = 0,
         fullDiskAccess: FullDiskAccessStatus = .granted, showsLogicalSize: Bool = true) {
        self.formatter = formatter
        self.isScanning = isScanning
        self.zoomRoot = zoomRoot
        self.fullDiskAccess = fullDiskAccess
        self.showsLogicalSize = showsLogicalSize
    }
}

enum TreeRowFormat {
    static let lowerBoundTooltip = String(localized: "Not fully scanned, lower bound", bundle: .l10n,
                                          comment: "Tooltip on a folder's size: the scan did not finish inside it, so the size is a minimum.")
    static let otherVolumeNote = String(localized: "Other volume, not scanned", bundle: .l10n,
                                        comment: "Grey note after a name in the tree: another disk is mounted at this folder.")
    static let cloudFolderNote = String(localized: "In iCloud, not downloaded", bundle: .l10n,
                                        comment: "Grey note after a folder name in the tree: the folder is only in iCloud.")
    static let notScannedNote = String(localized: "Not scanned", bundle: .l10n,
                                       comment: "Grey note after a folder name in the tree: the scan ended before the folder was listed.")
    /// "No size": what the Size cell says to VoiceOver and in its tooltip when there is no size.
    static let noSizeText = String(localized: "No size", bundle: .l10n,
                                   comment: "Size cell tooltip and VoiceOver text when the item has no size.")
    static let notListedYetText = String(localized: "Not listed yet", bundle: .l10n,
                                         comment: "Size cell tooltip and VoiceOver text: the scan has not listed this folder yet.")
    /// Joins the phrases VoiceOver reads for one cell ("Photos, folder, needs Full Disk Access").
    static let spokenSeparator = String(localized: ", ", bundle: .l10n,
                                        comment: "Separator between the phrases VoiceOver reads for one tree cell, as in “Photos, folder, needs Full Disk Access”.")

    @MainActor
    static func content(for id: NodeID, in tree: FileTree, context: TreeRowContext) -> TreeRowContent {
        let i = Int(id)
        let flags = tree.nodeFlags(id)
        let fmt = context.formatter
        let isDir = flags.contains(.directory)
        let state = tree.directoryState(id)
        let pending = state == .pending && !flags.contains(.incomplete)

        // Name column.
        var icon: TreeRowContent.IconKind
        var note: String?
        var glyphs: [TreeRowContent.Glyph] = []
        var nameTooltip: String?
        if flags.contains(.mountPoint) {
            icon = .volume
            note = otherVolumeNote
            nameTooltip = String(localized: "Another volume is mounted here. It was not scanned.", bundle: .l10n,
                                 comment: "Tooltip on a tree row that is a mount point of another disk.")
        } else if isDir {
            icon = flags.contains(.package) ? .package : .folder
            if flags.contains(.dataless) {
                note = cloudFolderNote
                nameTooltip = String(localized: "This folder is only in iCloud. It was not downloaded or scanned.", bundle: .l10n,
                                     comment: "Tooltip on the name of a folder that is only in iCloud.")
            } else if let cause = tree.inaccessibleCause(id) {
                note = inaccessibleNote(cause, access: context.fullDiskAccess)
                nameTooltip = inaccessibleTooltip(cause, access: context.fullDiskAccess)
                glyphs.append(.lock)
            } else if flags.contains(.incomplete) {
                note = notScannedNote
                nameTooltip = String(localized: "The scan ended before this folder was listed.", bundle: .l10n,
                                     comment: "Tooltip on the name of a folder the scan never listed.")
            }
        } else if flags.contains(.symlink) {
            icon = .symlink
            nameTooltip = String(localized: "Symbolic link (not followed)", bundle: .l10n,
                                 comment: "Tooltip on the name of a symbolic link in the tree.")
        } else if flags.contains(.special) {
            icon = .special
        } else {
            icon = .file(tree.ext[i])
        }
        if flags.contains(.hardLink), let info = tree.hardLinkInfo(id) {
            glyphs.append(.hardLink)
            nameTooltip = hardLinkTooltip(info, id: id, tree: tree, fmt: fmt)
        }
        if isDir && id == context.zoomRoot && id != 0 {
            glyphs.append(.zoomRoot)
        }

        // Size column.
        var sizeText: String
        var badge = TreeRowContent.SizeBadge.none
        var dimmed = false
        let alloc = tree.allocatedSize(id)
        let logical = tree.logicalSize[i]
        var tooltip: String?
        switch SizeFormatter.placeholder(for: flags) {
        case .unavailable:
            sizeText = SizeFormatter.unavailable
            tooltip = flags.contains(.mountPoint)
                ? String(localized: "Another volume, not scanned", bundle: .l10n,
                         comment: "Tooltip on the Size cell of a mount point of another disk.")
                : (tree.inaccessibleCause(id).map { inaccessibleTooltip($0, access: context.fullDiskAccess) } ?? noSizeText)
        case .zero:
            sizeText = SizeFormatter.zeroBytes
            badge = .cloud
            if logical > 0 {
                tooltip = String(localized: "\(fmt.string(logical)) in iCloud, zero bytes on this Mac", bundle: .l10n,
                                 comment: "Size cell tooltip of a cloud-only item. %@ is its size in iCloud, such as 1.20 GB.")
            } else if isDir {
                tooltip = String(localized: "In iCloud, not downloaded, zero bytes on this Mac", bundle: .l10n,
                                 comment: "Size cell tooltip of a cloud-only folder.")
            } else {
                tooltip = String(localized: "In iCloud, zero bytes on this Mac", bundle: .l10n,
                                 comment: "Size cell tooltip of a cloud-only file.")
            }
        case nil:
            if pending {
                sizeText = ""
                tooltip = notListedYetText
            } else {
                sizeText = fmt.string(alloc)
                var lines: [String] = []
                if flags.contains(.incomplete) || flags.contains(.containsIncomplete) {
                    badge = .lowerBound
                    lines.append(lowerBoundTooltip)
                }
                if context.showsLogicalSize { lines.append(sizeTooltip(allocated: alloc, logical: logical, fmt: fmt)) }
                if flags.contains(.hardLink) && !flags.contains(.hardLinkOwner) {
                    dimmed = true
                    if let info = tree.hardLinkInfo(id) {
                        lines.append(String(localized: "Hard link, counted at \(tree.path(of: info.owner))", bundle: .l10n,
                                            comment: "Size cell tooltip line. %@ is the path of the hard link whose size is counted."))
                    }
                }
                if flags.contains(.clone) {
                    lines.append(String(localized: "APFS clone: may free less space than shown", bundle: .l10n,
                                        comment: "Size cell tooltip line for a file that shares storage with a copy (APFS clone)."))
                }
                if flags.contains(.sizeApproximate) {
                    lines.append(String(localized: "Estimated from the logical size", bundle: .l10n,
                                        comment: "Size cell tooltip line: the on-disk size is an estimate."))
                }
                tooltip = lines.isEmpty ? nil : lines.joined(separator: "\n")
            }
        }
        let spinner = context.isScanning && isDir && !flags.contains(.incomplete)
            && (state == .pending || (state == .listed && tree.pendingDescendants(id) > 0))

        // % of parent.
        var fraction: Double?
        let p = tree.parent[i]
        if p != FileTree.noParent && !pending && SizeFormatter.placeholder(for: flags) != .unavailable {
            fraction = percentOfParent(child: tree.size[i], parent: tree.size[Int(p)])
        }
        let percentText = fraction.map(percentString) ?? ""

        // Items, Modified.
        var itemsText = ""
        var itemsSpoken = ""
        if isDir && !pending && SizeFormatter.placeholder(for: flags) != .unavailable && !flags.contains(.dataless) {
            itemsText = fmt.count(Int(tree.itemCount[i]))
            itemsSpoken = fmt.items(Int(tree.itemCount[i]))
        }
        let modifiedText = tree.mtime[i] > 0 ? dateString(tree.mtime[i]) : ""

        // VoiceOver.
        var spoken = [tree.name(id)]
        if let kind = accessibilityKind(icon) { spoken.append(kind) }
        if let note, icon != .volume { spoken.append(note.prefix(1).lowercased() + note.dropFirst()) }
        if glyphs.contains(.hardLink) {
            spoken.append(String(localized: "hard link", bundle: .l10n,
                                 comment: "VoiceOver phrase after a name in the tree: the item is a hard link."))
        }
        if glyphs.contains(.zoomRoot) {
            spoken.append(String(localized: "treemap zoomed here", bundle: .l10n,
                                 comment: "VoiceOver phrase after a folder name: the treemap is zoomed to this folder."))
        }
        if spinner {
            spoken.append(String(localized: "still scanning", bundle: .l10n,
                                 comment: "VoiceOver phrase after a folder name: the scan is still inside this folder."))
        }
        let spokenSize: String
        if pending && SizeFormatter.placeholder(for: flags) == nil {
            spokenSize = spinner ? notListedYetText : noSizeText
        } else {
            var parts = [sizeText == SizeFormatter.unavailable ? noSizeText : sizeText]
            switch badge {
            case .lowerBound:
                parts.append(String(localized: "lower bound, not fully scanned", bundle: .l10n,
                                    comment: "VoiceOver phrase after a size: the folder was not fully scanned, so the size is a minimum."))
            case .cloud:
                parts.append(String(localized: "in iCloud, not downloaded", bundle: .l10n,
                                    comment: "VoiceOver phrase after a size: the item is only in iCloud."))
            case .none: break
            }
            if dimmed {
                parts.append(String(localized: "hard link counted elsewhere", bundle: .l10n,
                                    comment: "VoiceOver phrase after a size: this hard link's size is counted at another link."))
            }
            spokenSize = parts.joined(separator: spokenSeparator)
        }

        return TreeRowContent(name: tree.name(id), icon: icon, note: note, glyphs: glyphs, nameTooltip: nameTooltip,
                              sizeText: sizeText, sizeDimmed: dimmed, sizeBadge: badge, sizeTooltip: tooltip,
                              showsSpinner: spinner, fraction: fraction, percentText: percentText,
                              itemsText: itemsText, itemsSpoken: itemsSpoken, modifiedText: modifiedText,
                              accessibilityName: spoken.joined(separator: spokenSeparator), accessibilitySize: spokenSize)
    }

    /// The kind VoiceOver reads after the name. Plain files say nothing extra.
    static func accessibilityKind(_ icon: TreeRowContent.IconKind) -> String? {
        switch icon {
        case .folder: return String(localized: "folder", bundle: .l10n, comment: "VoiceOver kind after a name in the tree (noun).")
        case .package: return String(localized: "package", bundle: .l10n,
                                     comment: "VoiceOver kind after a name in the tree (noun): an app or bundle shown as one file.")
        case .file: return nil
        case .symlink: return String(localized: "symbolic link, not followed", bundle: .l10n,
                                     comment: "VoiceOver kind after a name in the tree.")
        case .special: return String(localized: "special file", bundle: .l10n,
                                     comment: "VoiceOver kind after a name in the tree (noun): a device, socket or pipe.")
        case .volume: return String(localized: "other volume, not scanned", bundle: .l10n,
                                    comment: "VoiceOver kind after a name in the tree: another disk is mounted here.")
        }
    }

    /// Share of the parent, clamped to 0...1. A zero-size parent gives 0 (never NaN).
    static func percentOfParent(child: UInt64, parent: UInt64) -> Double {
        guard parent > 0 else { return 0 }
        return min(1, Double(child) / Double(parent))
    }

    /// "42.1%", "100%", "<0.1%" for a tiny non-zero share, "0%" for zero, in the user's locale.
    static func percentString(_ f: Double) -> String {
        ExtensionText.percent(f, decimalSeparator: Locale.current.decimalSeparator ?? ".")
    }

    static func sizeTooltip(allocated: UInt64, logical: UInt64, fmt: SizeFormatter) -> String {
        String(localized: "\(fmt.string(allocated)) on disk (\(byteCount(allocated)))", bundle: .l10n,
               comment: "Size cell tooltip line. %1$@ is the size on disk, such as 2.00 MB; %2$@ is the same size in bytes, such as 1,999,000 bytes.")
            + "\n"
            + String(localized: "\(fmt.string(logical)) logical size (\(byteCount(logical)))", bundle: .l10n,
                     comment: "Size cell tooltip line. %1$@ is the logical (content) size, such as 2.00 MB; %2$@ is the same size in bytes, such as 1,999,000 bytes.")
    }

    /// An exact byte count with its unit: "1 byte", "1,999,000 bytes" (the user's grouping).
    static func byteCount(_ bytes: UInt64) -> String {
        String(localized: "\(Int(clamping: bytes)) bytes", bundle: .l10n,
               comment: "An exact size in bytes, in tooltips. %lld is the number of bytes.")
    }

    static func inaccessibleNote(_ cause: InaccessibleCause, access: FullDiskAccessStatus) -> String {
        switch cause {
        case .privacy:
            switch access {
            case .granted: return String(localized: "Protected by macOS", bundle: .l10n,
                                         comment: "Grey note after a folder name: macOS privacy protection blocks it.")
            case .notGranted: return String(localized: "Needs Full Disk Access", bundle: .l10n,
                                            comment: "Grey note after a folder name: the app needs Full Disk Access to read it.")
            case .unknown: return String(localized: "May need Full Disk Access", bundle: .l10n,
                                         comment: "Grey note after a folder name: the app may need Full Disk Access to read it.")
            }
        case .permissions: return String(localized: "No permission", bundle: .l10n,
                                         comment: "Grey note after a folder name: file permissions do not allow reading it.")
        case .other: return String(localized: "Could not be read", bundle: .l10n,
                                   comment: "Grey note after a folder name: reading it failed.")
        }
    }

    static func inaccessibleTooltip(_ cause: InaccessibleCause, access: FullDiskAccessStatus) -> String {
        switch cause {
        case .privacy:
            return access.isGranted
                ? String(localized: "macOS protects this folder (privacy or System Integrity Protection).", bundle: .l10n,
                         comment: "Tooltip on a folder macOS blocks even with Full Disk Access.")
                : String(localized: "macOS privacy protection blocked this folder. Full Disk Access would let MikeDirStat read it.",
                         bundle: .l10n, comment: "Tooltip on a folder macOS privacy protection blocks.")
        case .permissions:
            return String(localized: "This folder belongs to another user or the system.", bundle: .l10n,
                          comment: "Tooltip on a folder whose permissions do not allow reading it.")
        case .other(let e):
            return String(localized: "This folder could not be read: \(String(cString: strerror(e))).", bundle: .l10n,
                          comment: "Tooltip on a folder that failed to read. %@ is the system's error message (English).")
        }
    }

    @MainActor
    static func hardLinkTooltip(_ info: HardLinkInfo, id: NodeID, tree: FileTree, fmt: SizeFormatter) -> String {
        let links = String(localized: "\(Int(info.linkCount)) links", bundle: .l10n,
                           comment: "Number of hard links to a file, inside the hard link tooltip. %lld is the count.")
        var s = info.isOwner
            ? String(localized: "Hard link (\(links)), counted here", bundle: .l10n,
                     comment: "Tooltip on a hard link's name. %@ is the number of links, such as “3 links”; the file's size is counted at this link.")
            : String(localized: "Hard link (\(links)), counted at \(tree.path(of: info.owner))", bundle: .l10n,
                     comment: "Tooltip on a hard link's name. %1$@ is the number of links, such as “3 links”; %2$@ is the path of the link whose size is counted.")
        if info.hasUnseenLinks {
            s += "\n" + String(localized: "Some links are outside this scan", bundle: .l10n,
                               comment: "Second line of a hard link's tooltip: other links to the file are outside the scanned folder.")
        }
        return s
    }

    @MainActor private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        f.locale = .autoupdatingCurrent
        return f
    }()

    @MainActor
    static func dateString(_ seconds: UInt32) -> String {
        dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}
