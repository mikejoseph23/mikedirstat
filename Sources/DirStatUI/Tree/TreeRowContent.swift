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
    static let lowerBoundTooltip = "Not fully scanned, lower bound"
    static let otherVolumeNote = "Other volume, not scanned"
    static let cloudFolderNote = "In iCloud, not downloaded"
    static let notScannedNote = "Not scanned"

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
            nameTooltip = "Another volume is mounted here. It was not scanned."
        } else if isDir {
            icon = flags.contains(.package) ? .package : .folder
            if flags.contains(.dataless) {
                note = cloudFolderNote
                nameTooltip = "This folder is only in iCloud. It was not downloaded or scanned."
            } else if let cause = tree.inaccessibleCause(id) {
                note = inaccessibleNote(cause, access: context.fullDiskAccess)
                nameTooltip = inaccessibleTooltip(cause, access: context.fullDiskAccess)
                glyphs.append(.lock)
            } else if flags.contains(.incomplete) {
                note = notScannedNote
                nameTooltip = "The scan ended before this folder was listed."
            }
        } else if flags.contains(.symlink) {
            icon = .symlink
            nameTooltip = "Symbolic link (not followed)"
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
            tooltip = flags.contains(.mountPoint) ? "Another volume, not scanned"
                : (tree.inaccessibleCause(id).map { inaccessibleTooltip($0, access: context.fullDiskAccess) } ?? "No size")
        case .zero:
            sizeText = SizeFormatter.zeroBytes
            badge = .cloud
            tooltip = logical > 0 ? "\(fmt.string(logical)) in iCloud, zero bytes on this Mac"
                : (isDir ? "In iCloud, not downloaded, zero bytes on this Mac" : "In iCloud, zero bytes on this Mac")
        case nil:
            if pending {
                sizeText = ""
                tooltip = "Not listed yet"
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
                        lines.append("Hard link, counted at \(tree.path(of: info.owner))")
                    }
                }
                if flags.contains(.clone) { lines.append("APFS clone: may free less space than shown") }
                if flags.contains(.sizeApproximate) { lines.append("Estimated from the logical size") }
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
        if isDir && !pending && SizeFormatter.placeholder(for: flags) != .unavailable && !flags.contains(.dataless) {
            itemsText = fmt.count(Int(tree.itemCount[i]))
        }
        let modifiedText = tree.mtime[i] > 0 ? dateString(tree.mtime[i]) : ""

        // VoiceOver.
        var spoken = [tree.name(id)]
        if let kind = accessibilityKind(icon) { spoken.append(kind) }
        if let note, icon != .volume { spoken.append(note.prefix(1).lowercased() + note.dropFirst()) }
        if glyphs.contains(.hardLink) { spoken.append("hard link") }
        if glyphs.contains(.zoomRoot) { spoken.append("treemap zoomed here") }
        if spinner { spoken.append("still scanning") }
        let spokenSize: String
        if pending && SizeFormatter.placeholder(for: flags) == nil {
            spokenSize = spinner ? "Not listed yet" : "No size"
        } else {
            var parts = [sizeText == SizeFormatter.unavailable ? "No size" : sizeText]
            switch badge {
            case .lowerBound: parts.append("lower bound, not fully scanned")
            case .cloud: parts.append("in iCloud, not downloaded")
            case .none: break
            }
            if dimmed { parts.append("hard link counted elsewhere") }
            spokenSize = parts.joined(separator: ", ")
        }

        return TreeRowContent(name: tree.name(id), icon: icon, note: note, glyphs: glyphs, nameTooltip: nameTooltip,
                              sizeText: sizeText, sizeDimmed: dimmed, sizeBadge: badge, sizeTooltip: tooltip,
                              showsSpinner: spinner, fraction: fraction, percentText: percentText,
                              itemsText: itemsText, modifiedText: modifiedText,
                              accessibilityName: spoken.joined(separator: ", "), accessibilitySize: spokenSize)
    }

    /// The kind VoiceOver reads after the name. Plain files say nothing extra.
    static func accessibilityKind(_ icon: TreeRowContent.IconKind) -> String? {
        switch icon {
        case .folder: return "folder"
        case .package: return "package"
        case .file: return nil
        case .symlink: return "symbolic link, not followed"
        case .special: return "special file"
        case .volume: return "other volume, not scanned"
        }
    }

    /// Share of the parent, clamped to 0...1. A zero-size parent gives 0 (never NaN).
    static func percentOfParent(child: UInt64, parent: UInt64) -> Double {
        guard parent > 0 else { return 0 }
        return min(1, Double(child) / Double(parent))
    }

    /// "42.1%", "100%", "<0.1%" for a tiny non-zero share, "0%" for zero.
    static func percentString(_ f: Double) -> String {
        if f <= 0 { return "0%" }
        if f >= 1 { return "100%" }
        let tenths = (f * 1000).rounded()
        if tenths < 1 { return "<0.1%" }
        if tenths >= 1000 { return "100%" }
        let sep = Locale.current.decimalSeparator ?? "."
        return "\(Int(tenths) / 10)\(sep)\(Int(tenths) % 10)%"
    }

    static func sizeTooltip(allocated: UInt64, logical: UInt64, fmt: SizeFormatter) -> String {
        "\(fmt.string(allocated)) on disk (\(fmt.count(Int(clamping: allocated))) bytes)\n"
            + "\(fmt.string(logical)) logical size (\(fmt.count(Int(clamping: logical))) bytes)"
    }

    static func inaccessibleNote(_ cause: InaccessibleCause, access: FullDiskAccessStatus) -> String {
        switch cause {
        case .privacy:
            switch access {
            case .granted: return "Protected by macOS"
            case .notGranted: return "Needs Full Disk Access"
            case .unknown: return "May need Full Disk Access"
            }
        case .permissions: return "No permission"
        case .other: return "Could not be read"
        }
    }

    static func inaccessibleTooltip(_ cause: InaccessibleCause, access: FullDiskAccessStatus) -> String {
        switch cause {
        case .privacy:
            return access.isGranted ? "macOS protects this folder (privacy or System Integrity Protection)."
                : "macOS privacy protection blocked this folder. Full Disk Access would let MikeDirStat read it."
        case .permissions:
            return "This folder belongs to another user or the system."
        case .other(let e):
            return "This folder could not be read: \(String(cString: strerror(e)))."
        }
    }

    @MainActor
    static func hardLinkTooltip(_ info: HardLinkInfo, id: NodeID, tree: FileTree, fmt: SizeFormatter) -> String {
        var s = "Hard link (\(info.linkCount) links)"
        if info.isOwner {
            s += ", counted here"
        } else {
            s += ", counted at \(tree.path(of: info.owner))"
        }
        if info.hasUnseenLinks { s += "\nSome links are outside this scan" }
        return s
    }

    @MainActor private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    @MainActor
    static func dateString(_ seconds: UInt32) -> String {
        dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}
