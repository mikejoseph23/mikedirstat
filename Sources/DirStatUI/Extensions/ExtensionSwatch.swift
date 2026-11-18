import AppKit
import DirStatCore

/// Swatch colors. The colors themselves come from the treemap's `TreemapPalette` (built over
/// the frozen `ExtensionStats.paletteSlot`), so the list and the treemap can never disagree
/// and nothing changes color for the life of the loaded tree (P1-55). This is the only place
/// the extension list touches the palette.
enum ExtensionSwatchColor {
    /// The shared "other" gray (`TreemapPalette`'s last slot, white at palette brightness 0.6),
    /// used only if an extension ID is somehow outside the palette.
    static let other = SIMD3<Float>(153, 153, 153)

    /// Palette colors indexed by extension ID, RGB 0...255.
    static func palette(for tree: FileTree) -> [SIMD3<Float>] {
        TreemapPalette(tree: tree).colors
    }

    /// The cushion's brightest point: what the middle of a treemap tile of this color looks
    /// like (palette color times the shaded intensity at a flat normal).
    static let peakIntensity: Float = {
        let p = CushionParams()
        let lz = min(p.normalizedLight.z, 1)
        return ((1 - p.ambient) * lz + p.ambient) * p.contrast
    }()

    /// The palette color scaled by `intensity`, clamped, as an sRGB `NSColor`.
    static func nsColor(_ c: SIMD3<Float>, intensity: Float = 1) -> NSColor {
        let v = pointwiseMin(c * intensity, SIMD3<Float>(repeating: 255)) / 255
        return NSColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: 1)
    }
}

/// A small rounded square in an extension's treemap color, lightly cushioned (bright top
/// left, darker bottom right) so it reads like a tile of the treemap rather than a flat chip.
final class ExtensionSwatchView: NSView {
    var color = ExtensionSwatchColor.other {
        didSet { if color != oldValue { needsDisplay = true } }
    }

    static let side: CGFloat = 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let side = Self.side
        let r = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            .integral
        let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
        let peak = ExtensionSwatchColor.peakIntensity
        let light = ExtensionSwatchColor.nsColor(color, intensity: peak)
        let dark = ExtensionSwatchColor.nsColor(color, intensity: peak * 0.72)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let g = NSGradient(starting: light, ending: dark) {
            // Light from the top left, as in the treemap's cushions.
            g.draw(in: path, relativeCenterPosition: NSPoint(x: -0.35, y: 0.35))
        }
        NSGraphicsContext.restoreGraphicsState()
        // A hairline edge so pale colors (the gray, yellow) stay visible on any background.
        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
        let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.25, dy: 0.25), xRadius: 2.75, yRadius: 2.75)
        edge.lineWidth = 0.5
        edge.stroke()
    }
}
