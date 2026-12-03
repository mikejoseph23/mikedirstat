import AppKit
import DirStatCore
import UniformTypeIdentifiers

/// Fonts and metrics shared by the tree's cells: Finder list view proportions, tabular
/// figures for every number.
@MainActor
enum TreeStyle {
    static let fontSize: CGFloat = NSFont.systemFontSize
    static let rowHeight: CGFloat = 20
    static let font = NSFont.systemFont(ofSize: fontSize)
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
    static let noteFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
    static let percentFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    static let iconSize: CGFloat = 16
    static let glyphConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
    static let badgeConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)

    static func symbol(_ name: String, _ config: NSImage.SymbolConfiguration = glyphConfig, label: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(config)
    }

    static func label(_ font: NSFont, alignment: NSTextAlignment = .left) -> NSTextField {
        let f = NSTextField(labelWithString: "")
        f.font = font
        f.alignment = alignment
        f.lineBreakMode = .byTruncatingTail
        f.cell?.truncatesLastVisibleLine = true
        f.usesSingleLineMode = true
        f.maximumNumberOfLines = 1
        f.translatesAutoresizingMaskIntoConstraints = true
        return f
    }

    /// What VoiceOver reads for a label. A text field's accessibility is served by its cell,
    /// so the value goes on both.
    static func setSpoken(_ field: NSTextField, _ text: String) {
        field.setAccessibilityValue(text)
        field.cell?.setAccessibilityValue(text)
    }

    /// Hides a decorative view (and its cell) from accessibility.
    static func hideFromAccessibility(_ view: NSControl) {
        view.setAccessibilityElement(false)
        view.cell?.setAccessibilityElement(false)
    }

    /// Width of `text` in `font`, rounded up.
    static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
    }

    /// Vertically centers a one-line label of `font` in `bounds`.
    static func lineFrame(x: CGFloat, width: CGFloat, in bounds: NSRect, font: NSFont) -> NSRect {
        let h = ceil(font.ascender - font.descender + font.leading) + 1
        return NSRect(x: x, y: floor((bounds.height - h) / 2), width: max(0, width), height: h)
    }
}

/// Icons by kind, cached: per extension for files, per node for packages and volumes.
@MainActor
final class TreeIconCache {
    private var byExtension: [UInt16: NSImage] = [:]
    private var byNode: [NodeID: NSImage] = [:]
    private lazy var folder = icon(for: .folder)
    private lazy var symlink = icon(for: .symbolicLink)
    private lazy var special = icon(for: .item)
    private lazy var volume = icon(for: .volume)

    func reset() {
        byNode.removeAll()
    }

    func image(for kind: TreeRowContent.IconKind, id: NodeID, tree: FileTree) -> NSImage {
        switch kind {
        case .folder: return folder
        case .symlink: return symlink
        case .special: return special
        case .volume:
            return cached(id) { NSWorkspace.shared.icon(forFile: tree.path(of: id)) } ?? volume
        case .package:
            return cached(id) { NSWorkspace.shared.icon(forFile: tree.path(of: id)) } ?? folder
        case .file(let ext):
            if let hit = byExtension[ext] { return hit }
            let names = tree.extensionTable.names
            let name = Int(ext) < names.count && ext != ExtensionTable.none ? names[Int(ext)] : ""
            let type = name.isEmpty ? UTType.data : (UTType(filenameExtension: name) ?? .data)
            let img = icon(for: type)
            byExtension[ext] = img
            return img
        }
    }

    private func cached(_ id: NodeID, _ make: () -> NSImage) -> NSImage? {
        if let hit = byNode[id] { return hit }
        let img = make()
        img.size = NSSize(width: TreeStyle.iconSize, height: TreeStyle.iconSize)
        byNode[id] = img
        return img
    }

    private func icon(for type: UTType) -> NSImage {
        let img = NSWorkspace.shared.icon(for: type)
        img.size = NSSize(width: TreeStyle.iconSize, height: TreeStyle.iconSize)
        return img
    }
}

// MARK: Name

/// File icon, name, an optional grey note ("Other volume, not scanned") and small glyphs
/// (hard link, lock, zoom root).
final class TreeNameCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TreeNameCell")

    private let icon = NSImageView()
    private let nameField = TreeStyle.label(TreeStyle.font)
    private let noteField = TreeStyle.label(TreeStyle.noteFont)
    private var glyphViews: [NSImageView] = []
    private var glyphs: [TreeRowContent.Glyph] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = TreeNameCell.identifier
        icon.imageScaling = .scaleProportionallyDown
        nameField.lineBreakMode = .byTruncatingMiddle
        noteField.textColor = .tertiaryLabelColor
        for v in [icon, nameField, noteField] as [NSView] { addSubview(v) }
        imageView = icon
        textField = nameField
        // VoiceOver reads one string per cell (`accessibilityName`): the icon, the glyphs and
        // the note are folded into it.
        TreeStyle.hideFromAccessibility(icon)
        TreeStyle.hideFromAccessibility(noteField)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ c: TreeRowContent, image: NSImage) {
        icon.image = image
        nameField.stringValue = c.name
        TreeStyle.setSpoken(nameField, c.accessibilityName)
        noteField.stringValue = c.note ?? ""
        noteField.isHidden = c.note == nil
        toolTip = c.nameTooltip
        if c.glyphs != glyphs {
            glyphs = c.glyphs
            glyphViews.forEach { $0.removeFromSuperview() }
            glyphViews = c.glyphs.map { g in
                let v = NSImageView()
                switch g {
                case .hardLink: v.image = TreeStyle.symbol("link", label: String(localized: "Hard link", bundle: .l10n,
                                                                                 comment: "VoiceOver description of the hard link glyph after a name."))
                case .lock: v.image = TreeStyle.symbol("lock.fill", label: String(localized: "No access", bundle: .l10n,
                                                                                 comment: "VoiceOver description of the lock glyph after a folder name the app could not read."))
                case .zoomRoot:
                    v.image = TreeStyle.symbol("magnifyingglass", label: String(localized: "Treemap zoomed here", bundle: .l10n,
                                                                                 comment: "VoiceOver description of the glyph after the folder the treemap is zoomed to."))
                    v.toolTip = String(localized: "The treemap is zoomed to this folder", bundle: .l10n,
                                                  comment: "Tooltip on the glyph after the folder the treemap is zoomed to.")
                }
                TreeStyle.hideFromAccessibility(v)
                addSubview(v)
                return v
            }
            updateColors()
        }
        needsLayout = true
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        let emphasized = backgroundStyle == .emphasized
        noteField.textColor = emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75) : .tertiaryLabelColor
        for (g, v) in zip(glyphs, glyphViews) {
            v.contentTintColor = emphasized ? .alternateSelectedControlTextColor
                : (g == .zoomRoot ? .controlAccentColor : .secondaryLabelColor)
        }
    }

    override func layout() {
        super.layout()
        let b = bounds
        icon.frame = NSRect(x: 2, y: floor((b.height - TreeStyle.iconSize) / 2), width: TreeStyle.iconSize, height: TreeStyle.iconSize)
        var x = icon.frame.maxX + 5
        let right = b.width - 4
        // Glyphs and note take what they need; the name truncates in the middle.
        let glyphW: CGFloat = 13
        let glyphsWidth = CGFloat(glyphViews.count) * (glyphW + 3)
        let noteWidth = noteField.isHidden ? 0 : TreeStyle.textWidth(noteField.stringValue, TreeStyle.noteFont) + 6
        let nameNeed = TreeStyle.textWidth(nameField.stringValue, TreeStyle.font)
        let nameWidth = max(24, min(nameNeed, right - x - glyphsWidth - noteWidth))
        nameField.frame = TreeStyle.lineFrame(x: x, width: nameWidth, in: b, font: TreeStyle.font)
        x = nameField.frame.maxX
        for v in glyphViews {
            x += 3
            v.frame = NSRect(x: x, y: floor((b.height - 12) / 2), width: glyphW, height: 12)
            x += glyphW
        }
        if !noteField.isHidden {
            x += 6
            noteField.frame = TreeStyle.lineFrame(x: x, width: max(0, right - x), in: b, font: TreeStyle.noteFont)
        }
    }
}

// MARK: Size

/// Right-aligned size with a spinner (still scanning) or a badge (lower bound, cloud) to its left.
final class TreeSizeCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TreeSizeCell")

    private let field = TreeStyle.label(TreeStyle.numberFont, alignment: .right)
    private let badge = NSImageView()
    private let spinner = NSProgressIndicator()
    private var dimmed = false
    private var badgeKind = TreeRowContent.SizeBadge.none

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = TreeSizeCell.identifier
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.isIndeterminate = true
        for v in [field, badge, spinner] as [NSView] { addSubview(v) }
        textField = field
        TreeStyle.hideFromAccessibility(badge)
        spinner.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ c: TreeRowContent) {
        field.stringValue = c.sizeText
        TreeStyle.setSpoken(field, c.accessibilitySize)
        toolTip = c.sizeTooltip
        dimmed = c.sizeDimmed
        if c.sizeBadge != badgeKind {
            badgeKind = c.sizeBadge
            switch c.sizeBadge {
            case .none: badge.image = nil
            case .lowerBound: badge.image = TreeStyle.symbol("circle.lefthalf.filled", TreeStyle.badgeConfig,
                                                            label: String(localized: "Lower bound", bundle: .l10n,
                                                                          comment: "VoiceOver description of the half-circle badge beside a size that is a minimum."))
            case .cloud: badge.image = TreeStyle.symbol("icloud", TreeStyle.badgeConfig,
                                                       label: String(localized: "In iCloud", bundle: .l10n,
                                                                     comment: "VoiceOver description of the cloud badge beside a size."))
            }
        }
        badge.isHidden = c.sizeBadge == .none
        badge.toolTip = c.sizeBadge == .lowerBound ? TreeRowFormat.lowerBoundTooltip : nil
        if c.showsSpinner != spinnerRunning {
            spinnerRunning = c.showsSpinner
            if spinnerRunning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        }
        updateColors()
        needsLayout = true
    }

    private var spinnerRunning = false

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        let emphasized = backgroundStyle == .emphasized
        field.textColor = dimmed ? (emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.7) : .tertiaryLabelColor)
            : .labelColor
        badge.contentTintColor = emphasized ? .alternateSelectedControlTextColor
            : (badgeKind == .lowerBound ? .systemOrange : .secondaryLabelColor)
    }

    override func layout() {
        super.layout()
        let b = bounds
        let textW = min(b.width - 4, TreeStyle.textWidth(field.stringValue, TreeStyle.numberFont))
        field.frame = TreeStyle.lineFrame(x: b.width - 4 - textW, width: textW, in: b, font: TreeStyle.numberFont)
        let lead = field.stringValue.isEmpty ? b.width - 4 : field.frame.minX - 4
        badge.frame = NSRect(x: lead - 12, y: floor((b.height - 12) / 2), width: 12, height: 12)
        let s: CGFloat = 12
        let spinX = badge.isHidden ? lead - s : badge.frame.minX - 3 - s
        spinner.isHidden = !spinnerRunning
        spinner.frame = NSRect(x: spinX, y: floor((b.height - s) / 2), width: s, height: s)
    }
}

// MARK: % of parent

/// A quiet bar for the share of the parent, with the number beside it.
final class PercentBar: NSView {
    var fraction: Double = 0 { didSet { if fraction != oldValue { needsDisplay = true } } }
    var emphasized = false { didSet { if emphasized != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = r.height / 2
        let track = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        // Increase Contrast: a visible track and a solid fill.
        let high = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        (emphasized ? NSColor.white.withAlphaComponent(high ? 0.35 : 0.22)
            : (high ? NSColor.tertiaryLabelColor : NSColor.quaternaryLabelColor)).setFill()
        track.fill()
        guard fraction > 0 else { return }
        var fill = r
        fill.size.width = max(r.height, r.width * CGFloat(fraction))
        let path = NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        // Dark mode needs a stronger fill to read against the dark track.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (emphasized ? NSColor.white.withAlphaComponent(high ? 1 : 0.85)
            : NSColor.controlAccentColor.withAlphaComponent(high ? 1 : (dark ? 0.85 : 0.55))).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class TreePercentCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TreePercentCell")

    private let bar = PercentBar()
    private let field = TreeStyle.label(TreeStyle.percentFont, alignment: .right)

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = TreePercentCell.identifier
        field.textColor = .secondaryLabelColor
        addSubview(bar)
        addSubview(field)
        textField = field
        bar.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ c: TreeRowContent) {
        field.stringValue = c.percentText
        let ofParent = c.percentText.isEmpty ? "" : String(localized: "\(c.percentText) of the enclosing folder", bundle: .l10n,
                                                           comment: "Tooltip and VoiceOver text of a % of Parent cell. %@ is a percentage, such as 42.1%.")
        TreeStyle.setSpoken(field, ofParent)
        bar.fraction = c.fraction ?? 0
        bar.isHidden = c.fraction == nil
        toolTip = c.fraction == nil ? nil : ofParent
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { bar.emphasized = backgroundStyle == .emphasized }
    }

    override func layout() {
        super.layout()
        let b = bounds
        let textW: CGFloat = 44
        field.frame = TreeStyle.lineFrame(x: b.width - 4 - textW, width: textW, in: b, font: TreeStyle.percentFont)
        let barH: CGFloat = 6
        bar.frame = NSRect(x: 4, y: floor((b.height - barH) / 2), width: max(0, field.frame.minX - 10), height: barH)
    }
}

// MARK: Plain text (Items, Modified)

final class TreeTextCell: NSTableCellView {
    static let itemsIdentifier = NSUserInterfaceItemIdentifier("TreeItemsCell")
    static let dateIdentifier = NSUserInterfaceItemIdentifier("TreeDateCell")

    private let field: NSTextField

    init(identifier id: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment, font: NSFont) {
        field = TreeStyle.label(font, alignment: alignment)
        super.init(frame: .zero)
        identifier = id
        field.textColor = .secondaryLabelColor
        addSubview(field)
        textField = field
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ text: String, spoken: String? = nil) {
        field.stringValue = text
        TreeStyle.setSpoken(field, spoken ?? text)
    }

    override func layout() {
        super.layout()
        field.frame = TreeStyle.lineFrame(x: 4, width: bounds.width - 8, in: bounds, font: field.font ?? TreeStyle.font)
    }
}
