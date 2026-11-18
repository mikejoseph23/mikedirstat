#!/usr/bin/env swift
// Generate AppIcon.icns: a small cushion-shaded treemap on a dark squircle, drawn at every
// iconset size from code so small sizes stay crisp. The cushions use the same shading as the
// app's treemap (van Wijk and van de Wetering, light from the top left), in the start
// screen mark's colors.
//
// The squircle is inset to 824/1024 of the canvas per Apple's icon grid; full-bleed artwork
// renders visibly larger than every other Dock icon.
//
// Usage: scripts/draw-app-icon.swift Sources/MikeDirStat/AppIcon.icns
// The .icns is committed; make-app.sh copies it into the bundle. Rerun after changing this.
import AppKit

guard CommandLine.arguments.count == 2 else {
    fputs("usage: draw-app-icon.swift <output.icns>\n", stderr)
    exit(2)
}
let outputPath = CommandLine.arguments[1]

struct RGB { var r, g, b: Double }
func rgb(_ hex: UInt32) -> RGB {
    RGB(r: Double((hex >> 16) & 0xFF) / 255, g: Double((hex >> 8) & 0xFF) / 255, b: Double(hex & 0xFF) / 255)
}

// The start screen's AppGlyph colors, plus a teal.
let blue = rgb(0x4078FA), coral = rgb(0xFA6B54), green = rgb(0x3DC78C)
let amber = rgb(0xFCC23D), violet = rgb(0x9E73F5), teal = rgb(0x33BFD9)

/// A treemap node: a leaf with a color, or a split into children along one axis.
indirect enum Node {
    case leaf(RGB)
    /// Children with weights; `horizontal` lays them out left to right.
    case split(horizontal: Bool, [(Double, Node)])
}

// A hand-placed layout that reads as a treemap at 16 px and still looks right at 1024.
let layout: Node = .split(horizontal: true, [
    (0.55, .split(horizontal: false, [
        (0.68, .leaf(blue)),
        (0.32, .split(horizontal: true, [(0.62, .leaf(teal)), (0.38, .leaf(blue))])),
    ])),
    (0.45, .split(horizontal: false, [
        (0.48, .leaf(coral)),
        (0.52, .split(horizontal: true, [
            (0.55, .leaf(green)),
            (0.45, .split(horizontal: false, [(0.55, .leaf(amber)), (0.45, .leaf(violet))])),
        ])),
    ])),
])

/// One drawn tile: its rectangle (pixels, y down), color and cushion surface (s1x, s2x, s1y, s2y).
struct Tile { var x0, y0, x1, y1: Double; var color: RGB; var s: (Double, Double, Double, Double) }

func addRidge(_ a: Double, _ b: Double, _ h: Double, _ s1: inout Double, _ s2: inout Double) {
    guard b > a else { return }
    s1 += 4 * h * (b + a) / (b - a)
    s2 -= 4 * h / (b - a)
}

func place(_ n: Node, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double,
           _ s: (Double, Double, Double, Double), _ h: Double, gap: Double, into tiles: inout [Tile]) {
    var s = s
    addRidge(x0, x1, h, &s.0, &s.1)
    addRidge(y0, y1, h, &s.2, &s.3)
    switch n {
    case .leaf(let c):
        tiles.append(Tile(x0: x0 + gap / 2, y0: y0 + gap / 2, x1: x1 - gap / 2, y1: y1 - gap / 2, color: c, s: s))
    case .split(let horizontal, let kids):
        let total = kids.reduce(0) { $0 + $1.0 }
        var at = horizontal ? x0 : y0
        let span = horizontal ? x1 - x0 : y1 - y0
        for (w, k) in kids {
            let next = at + span * w / total
            if horizontal {
                place(k, at, y0, next, y1, s, h * 0.85, gap: gap, into: &tiles)
            } else {
                place(k, x0, at, x1, next, s, h * 0.85, gap: gap, into: &tiles)
            }
            at = next
        }
    }
}

/// Rasterizes the treemap into an RGBA image of `side` pixels (row 0 at the top).
func treemapImage(side: Int, gap: Double) -> CGImage {
    var tiles: [Tile] = []
    place(layout, 0, 0, Double(side), Double(side), (0, 0, 0, 0), 0.26, gap: gap, into: &tiles)
    let light = { () -> (Double, Double, Double) in
        let v = (-1.0, -1.0, 10.0)
        let l = (v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot()
        return (v.0 / l, v.1 / l, v.2 / l)
    }()
    let ambient = 0.24, contrast = 0.88 / 0.6, brightness = 0.62
    var px = [UInt8](repeating: 0, count: side * side * 4)
    for t in tiles {
        // Palette brightness, like the app (WinDirStat's MakeBrightColor).
        let mean = (t.color.r + t.color.g + t.color.b) / 3
        let k = mean > 0 ? brightness / mean : 1
        let c = (min(1, t.color.r * k), min(1, t.color.g * k), min(1, t.color.b * k))
        for y in max(0, Int(t.y0.rounded())) ..< min(side, Int(t.y1.rounded())) {
            for x in max(0, Int(t.x0.rounded())) ..< min(side, Int(t.x1.rounded())) {
                let fx = Double(x) + 0.5, fy = Double(y) + 0.5
                let nx = -(2 * t.s.1 * fx + t.s.0), ny = -(2 * t.s.3 * fy + t.s.2)
                var cosa = (nx * light.0 + ny * light.1 + light.2) / (nx * nx + ny * ny + 1).squareRoot()
                cosa = min(1, cosa)
                let i = (max(0, (1 - ambient) * cosa) + ambient) * contrast
                let o = (y * side + x) * 4
                px[o] = UInt8(min(255, c.0 * i * 255))
                px[o + 1] = UInt8(min(255, c.1 * i * 255))
                px[o + 2] = UInt8(min(255, c.2 * i * 255))
                px[o + 3] = 255
            }
        }
    }
    let provider = CGDataProvider(data: Data(px) as CFData)!
    return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws the icon into the current graphics context at `px` square.
func drawIcon(px: CGFloat) {
    let u = px / 1024
    let small = px <= 32
    let squircleSize = (small ? 880 : 824) * u
    let margin = (px - squircleSize) / 2
    let rect = NSRect(x: margin, y: margin, width: squircleSize, height: squircleSize)
    let radius = squircleSize * 0.2237
    let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    // Baked drop shadow, like Apple's template icons. Skipped when tiny.
    if !small {
        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
        shadow.shadowOffset = NSSize(width: 0, height: -10 * u)
        shadow.shadowBlurRadius = 22 * u
        shadow.set()
        color(0x16191E).setFill()
        squircle.fill()
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    NSGraphicsContext.current?.saveGraphicsState()
    squircle.addClip()
    NSGradient(colors: [color(0x2F3540), color(0x15181D)])!.draw(in: rect, angle: -90)

    // The treemap, inset in the squircle with rounded corners.
    let inset = (small ? 0.13 : 0.155) * squircleSize
    let mapRect = rect.insetBy(dx: inset, dy: inset)
    let mapRadius = small ? mapRect.width * 0.10 : mapRect.width * 0.085
    let side = Int(mapRect.width.rounded())
    let image = treemapImage(side: max(side, 4), gap: small ? 1.0 : max(1.5, 9 * u))
    let mapPath = NSBezierPath(roundedRect: mapRect, xRadius: mapRadius, yRadius: mapRadius)
    if !small {
        NSGraphicsContext.current?.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        glow.shadowOffset = NSSize(width: 0, height: -6 * u)
        glow.shadowBlurRadius = 18 * u
        glow.set()
        color(0x101215).setFill()
        mapPath.fill()
        NSGraphicsContext.current?.restoreGraphicsState()
    }
    NSGraphicsContext.current?.saveGraphicsState()
    mapPath.addClip()
    color(0x101215).setFill()
    mapRect.fill()
    NSGraphicsContext.current?.cgContext.interpolationQuality = .high
    NSGraphicsContext.current?.cgContext.draw(image, in: mapRect)
    NSGraphicsContext.current?.restoreGraphicsState()

    // A hairline on the squircle's edge so the icon holds on dark backgrounds.
    if !small {
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5 * u, dy: 1.5 * u),
                                xRadius: radius - 1.5 * u, yRadius: radius - 1.5 * u)
        edge.lineWidth = 3 * u
        color(0xFFFFFF, 0.10).setStroke()
        edge.stroke()
    }
    NSGraphicsContext.current?.restoreGraphicsState()
}

func renderPNG(px: Int, to url: URL) {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 32
    )!
    let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    drawIcon(px: CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

let tmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

for size in [16, 32, 128, 256, 512] {
    renderPNG(px: size, to: tmp.appendingPathComponent("icon_\(size)x\(size).png"))
    renderPNG(px: size * 2, to: tmp.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", tmp.path, "-o", outputPath]
try! iconutil.run()
iconutil.waitUntilExit()
if ProcessInfo.processInfo.environment["KEEP_ICONSET"] == nil {
    try? FileManager.default.removeItem(at: tmp)
} else {
    print("Iconset kept at \(tmp.path)")
}
guard iconutil.terminationStatus == 0 else {
    fputs("iconutil failed\n", stderr)
    exit(1)
}
print("Wrote \(outputPath)")
