// Draws the website's favicons from the app icon.
// Usage: swift scripts/make-favicons.swift <icon_512x512@2x.png> <out-dir>
//   favicon.png           64 px, the icon's squircle cropped from the macOS icon grid margin
//   apple-touch-icon.png  180 px, the squircle on the icon's own bezel color (iOS masks it)
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let src = NSImage(contentsOfFile: args[1]),
      let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write("usage: make-favicons.swift <1024px icon png> <out-dir>\n".data(using: .utf8)!); exit(2)
}
// macOS icons draw the shape at 824/1024 of the canvas, centered.
let side = CGFloat(cg.width) * 824 / 1024
let inset = (CGFloat(cg.width) - side) / 2
let shape = cg.cropping(to: CGRect(x: inset, y: inset, width: side, height: side))!

func write(_ px: Int, background: CGColor?, bleed: CGFloat, to name: String) {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    if let bg = background { ctx.setFillColor(bg); ctx.fill(CGRect(x: 0, y: 0, width: px, height: px)) }
    let d = CGFloat(px) * (1 + bleed), o = (CGFloat(px) - d) / 2
    ctx.draw(shape, in: CGRect(x: o, y: o, width: d, height: d))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]).appendingPathComponent(name))
    print("wrote \(name) (\(px) px)")
}
write(64, background: nil, bleed: 0, to: "favicon.png")
// Overscale a little so the squircle's own rounded corners fall outside iOS's mask.
write(180, background: CGColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1), bleed: 0.12, to: "apple-touch-icon.png")
