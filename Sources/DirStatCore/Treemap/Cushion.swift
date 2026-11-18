import Foundation

/// Cushion shading parameters (van Wijk and van de Wetering), with WinDirStat's defaults.
public struct CushionParams: Sendable {
    /// Ridge height of the top level.
    public var height: Double = 0.38
    /// Ridge height multiplier per level.
    public var scaleFactor: Double = 0.91
    /// Ambient light share.
    public var ambient: Float = 0.13
    /// Overall brightness (applied against the palette brightness of 0.6).
    public var brightness: Float = 0.88
    /// Light direction before normalization (WinDirStat: from the top left, high above).
    public var lightX: Float = -1
    public var lightY: Float = -1
    public var lightZ: Float = 10

    public init() {}

    public var normalizedLight: SIMD3<Float> {
        let v = SIMD3<Float>(lightX, lightY, lightZ)
        return v / (v * v).sum().squareRoot()
    }

    /// Multiplier applied to the shaded intensity.
    public var contrast: Float { brightness / 0.6 }

    /// The allowed range of the lighting intensity (Settings: flat to strong). The flat end
    /// keeps a faint relief so neighboring tiles of one color stay apart.
    public static let lightingRange: ClosedRange<Double> = 0.2 ... 2

    /// These parameters with the ridge height scaled by `lighting` (clamped to
    /// `lightingRange`): the low end is nearly flat, 1 leaves them unchanged, 2 doubles the relief.
    /// A tile's flat center keeps its brightness at every setting, so the extension list's
    /// swatches match the treemap whatever the setting.
    public func withLighting(_ lighting: Double) -> CushionParams {
        guard lighting != 1 else { return self }
        var p = self
        p.height *= min(max(lighting, CushionParams.lightingRange.lowerBound), CushionParams.lightingRange.upperBound)
        return p
    }
}

/// Extension colors: a WinDirStat-style palette over the frozen palette slots.
public struct TreemapPalette: Sendable {
    /// RGB in 0...255, one entry per extension ID.
    public var colors: [SIMD3<Float>]
    /// Fill for pixels no tile covers (dark appearance; also the default).
    public static let background = SIMD3<Float>(40, 40, 40)
    /// Fill for pixels no tile covers in the light appearance.
    public static let lightBackground = SIMD3<Float>(222, 222, 222)

    /// The flat color of a palette slot (RGB 0...255) before cushion shading. Slots
    /// `0 ..< ExtensionStats.paletteSlotCount` are the top extensions by bytes; the last slot
    /// (`paletteSlotCount`, "other") is a neutral gray. The extension list draws its swatches
    /// with this, so both panes show the same color for an extension (P1-15, P1-55).
    public static func slotColor(_ slot: Int) -> SIMD3<Float> {
        bright(base[min(max(slot, 0), base.count - 1)])
    }

    /// The flat color of an extension (RGB 0...255).
    public func color(ext: UInt16) -> SIMD3<Float> {
        Int(ext) < colors.count ? colors[Int(ext)] : TreemapPalette.slotColor(ExtensionStats.paletteSlotCount)
    }

    static let base: [SIMD3<Float>] = [
        [0, 0, 255], [255, 0, 0], [0, 255, 0], [0, 255, 255], [255, 0, 255], [255, 255, 0],
        [150, 150, 255], [255, 150, 150], [150, 255, 150], [150, 255, 255], [255, 150, 255], [255, 255, 150],
        [255, 255, 255],
    ]

    /// Scales a color to the palette brightness (WinDirStat `MakeBrightColor`, 0.6).
    static func bright(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let target: Float = 0.6
        let b = c.sum() / 3 / 255
        guard b > 0 else { return c }
        var r = c * (target / b)
        // Spill overflow into the other channels, roughly like WinDirStat's NormalizeColor.
        for _ in 0 ..< 3 {
            let over = max(r.max() - 255, 0)
            if over <= 0 { break }
            for i in 0 ..< 3 where r[i] > 255 {
                let spill = (r[i] - 255) / 2
                r[i] = 255
                for j in 0 ..< 3 where j != i { r[j] = min(r[j] + spill, 255) }
            }
        }
        return r
    }

    /// Colors from the tree's frozen palette slots (P1-55): the top extensions by bytes get
    /// their own color, every other extension shares the last one. A tree that has not been
    /// finalized gets slots computed on the fly.
    public init(tree: FileTree) {
        let stats = tree.extensionStats ?? ExtensionStats(tree: tree)
        let count = max(tree.extensionTable.count, stats.paletteSlot.count)
        var colors = [SIMD3<Float>](repeating: TreemapPalette.bright(TreemapPalette.base[TreemapPalette.base.count - 1]), count: count)
        for (e, slot) in stats.paletteSlot.enumerated() {
            colors[e] = TreemapPalette.bright(TreemapPalette.base[min(Int(slot), TreemapPalette.base.count - 1)])
        }
        self.colors = colors
    }
}

/// Shared shading math, kept identical to the Metal fragment shader.
@inline(__always)
func cushionIntensity(nx: Float, ny: Float, light: SIMD3<Float>, ambient: Float, contrast: Float) -> Float {
    var cosa = (nx * light.x + ny * light.y + light.z) / (nx * nx + ny * ny + 1).squareRoot()
    if cosa > 1 { cosa = 1 }
    var pixel = (1 - ambient) * cosa
    if pixel < 0 { pixel = 0 }
    return (pixel + ambient) * contrast
}
