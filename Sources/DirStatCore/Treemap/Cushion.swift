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
}

/// Extension colors: extensions ranked by total bytes, cycling a WinDirStat-style palette.
public struct TreemapPalette: Sendable {
    /// RGB in 0...255, one entry per extension ID.
    public var colors: [SIMD3<Float>]
    public static let background = SIMD3<Float>(40, 40, 40)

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

    /// Ranks extensions by total file bytes and assigns palette colors in rank order.
    public init(tree: FileTree) {
        var totals = [UInt64](repeating: 0, count: tree.extensions.count)
        tree.ext.withUnsafeBufferPointer { ext in
            tree.size.withUnsafeBufferPointer { size in
                tree.flags.withUnsafeBufferPointer { flags in
                    for i in 0 ..< tree.count where flags[i] & FileTree.directoryFlag == 0 {
                        totals[Int(ext[i])] &+= size[i]
                    }
                }
            }
        }
        let ranked = totals.indices.sorted { totals[$0] > totals[$1] || (totals[$0] == totals[$1] && $0 < $1) }
        var colors = [SIMD3<Float>](repeating: TreemapPalette.bright([200, 200, 200]), count: tree.extensions.count)
        for (rank, e) in ranked.enumerated() {
            colors[e] = TreemapPalette.bright(TreemapPalette.base[rank % TreemapPalette.base.count])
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
