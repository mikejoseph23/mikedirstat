import CoreGraphics
import Dispatch
import Foundation

/// Renderer A: rasterizes cushions on the CPU into an RGBA bitmap in parallel horizontal bands
/// and wraps the bitmap in a `CGImage` without copying (the image owns the buffer).
///
/// Pixel coverage rule (same as the GPU rasterizer): a pixel belongs to a tile when its center
/// lies inside the tile, half-open on the right and bottom edges.
public struct CPUTreemapRenderer: Sendable {
    public var bandHeight = 16
    public var parallel = true

    public init() {}

    public struct Timing: Sendable {
        public var binning: Double = 0
        public var raster: Double = 0
        public var wrap: Double = 0
        public var total: Double { binning + raster + wrap }
    }

    /// Renders `layout` to a new `CGImage`. `background` (RGB 0...255) fills pixels no tile
    /// covers. When `cancel` fires, the remaining bands are skipped (the image is then
    /// incomplete and must be dropped by the caller).
    public func render(_ layout: TreemapLayout, palette: TreemapPalette, cushion: CushionParams = CushionParams(),
                       background: SIMD3<Float> = TreemapPalette.background, cancel: TreemapCancel? = nil) -> (CGImage, Timing) {
        var timing = Timing()
        let width = max(layout.width, 1), height = max(layout.height, 1)
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)

        let t0 = DispatchTime.now().uptimeNanoseconds
        let bandH = bandHeight
        let bands = (height + bandH - 1) / bandH
        // Bin tiles into bands (CSR: bandStart / items).
        var bandStart = [Int32](repeating: 0, count: bands + 1)
        var items: [UInt32] = []
        layout.rects.withUnsafeBufferPointer { rects in
            var counts = [Int32](repeating: 0, count: bands + 1)
            for r in rects {
                guard let (y0, y1) = rowSpan(r, height) else { continue }
                let b0 = y0 / bandH, b1 = (y1 - 1) / bandH
                for b in b0 ... b1 { counts[b] += 1 }
            }
            var acc: Int32 = 0
            for b in 0 ..< bands { bandStart[b] = acc; acc += counts[b] }
            bandStart[bands] = acc
            items = [UInt32](repeating: 0, count: Int(acc))
            var cursor = bandStart
            for (i, r) in rects.enumerated() {
                guard let (y0, y1) = rowSpan(r, height) else { continue }
                let b0 = y0 / bandH, b1 = (y1 - 1) / bandH
                for b in b0 ... b1 { items[Int(cursor[b])] = UInt32(i); cursor[b] += 1 }
            }
        }
        let t1 = DispatchTime.now().uptimeNanoseconds

        let light = cushion.normalizedLight
        let ambient = cushion.ambient
        let contrast = cushion.contrast
        let bgPixel = pack(background)
        layout.rects.withUnsafeBufferPointer { rects in
            palette.colors.withUnsafeBufferPointer { colors in
                items.withUnsafeBufferPointer { items in
                    bandStart.withUnsafeBufferPointer { bandStart in
                        let work: (Int) -> Void = { b in
                            let rowLo = b * bandH
                            let rowHi = min(rowLo + bandH, height)
                            (pixels + rowLo * width).update(repeating: bgPixel, count: (rowHi - rowLo) * width)
                            if let cancel, cancel.isCancelled { return }
                            for k in Int(bandStart[b]) ..< Int(bandStart[b + 1]) {
                                let r = rects[Int(items[k])]
                                guard let (ry0, ry1) = rowSpan(r, height) else { continue }
                                let x0 = max(Int((r.x - 0.5).rounded(.up)), 0)
                                let x1 = min(Int((r.x + r.w - 0.5).rounded(.up)), width)
                                if x1 <= x0 { continue }
                                let y0 = max(ry0, rowLo), y1 = min(ry1, rowHi)
                                let color = colors[Int(r.ext)]
                                for py in y0 ..< y1 {
                                    let v = Float(py) + 0.5 - r.y
                                    let ny = -(2 * r.s2y * v + r.s1y)
                                    let row = pixels + py * width
                                    for px in x0 ..< x1 {
                                        let u = Float(px) + 0.5 - r.x
                                        let nx = -(2 * r.s2x * u + r.s1x)
                                        let i = cushionIntensity(nx: nx, ny: ny, light: light, ambient: ambient, contrast: contrast)
                                        row[px] = pack(color * i)
                                    }
                                }
                            }
                        }
                        if parallel {
                            parallelFor(bands, work)
                        } else {
                            for b in 0 ..< bands { work(b) }
                        }
                    }
                }
            }
        }
        let t2 = DispatchTime.now().uptimeNanoseconds

        let image = makeImage(pixels: pixels, width: width, height: height)
        let t3 = DispatchTime.now().uptimeNanoseconds
        timing.binning = Double(t1 - t0) / 1e6
        timing.raster = Double(t2 - t1) / 1e6
        timing.wrap = Double(t3 - t2) / 1e6
        return (image, timing)
    }

    /// Wraps an RGBA8 buffer in a `CGImage` that frees it on release.
    /// With `alpha`, the buffer holds premultiplied RGBA (overlays); otherwise opaque RGBX.
    public static func makeImage(pixels: UnsafeMutablePointer<UInt32>, width: Int, height: Int, alpha: Bool = false) -> CGImage {
        let provider = CGDataProvider(dataInfo: nil, data: pixels, size: width * height * 4) { _, data, _ in
            data.deallocate()
        }!
        let info = alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: info.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func makeImage(pixels: UnsafeMutablePointer<UInt32>, width: Int, height: Int) -> CGImage {
        CPUTreemapRenderer.makeImage(pixels: pixels, width: width, height: height)
    }
}

/// Pixel rows covered by a tile (center rule), clipped to the image, or nil if none.
@inline(__always)
func rowSpan(_ r: TreemapRect, _ height: Int) -> (Int, Int)? {
    let y0 = max(Int((r.y - 0.5).rounded(.up)), 0)
    let y1 = min(Int((r.y + r.h - 0.5).rounded(.up)), height)
    return y1 > y0 ? (y0, y1) : nil
}

/// Packs RGB (0...255, clamped) into RGBA8 memory order with opaque alpha.
@inline(__always)
func pack(_ c: SIMD3<Float>) -> UInt32 {
    let r = UInt32(min(max(c.x, 0), 255))
    let g = UInt32(min(max(c.y, 0), 255))
    let b = UInt32(min(max(c.z, 0), 255))
    return r | g << 8 | b << 16 | 0xFF00_0000
}
