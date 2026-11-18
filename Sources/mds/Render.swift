import ArgumentParser
import DirStatCore
import Foundation

extension MDS {
    struct Render: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "render",
            abstract: "Render a synthetic tree's treemap offscreen to PNG with the Core Graphics and/or Metal renderer."
        )

        @Option(help: "Synthetic tree node count, e.g. 5M.")
        var nodes: String = "5M"

        @Option(help: "Random seed.")
        var seed: UInt64 = 42

        @Option(help: "Image size in pixels, WxH.")
        var size: String = "3000x1600"

        @Option(help: "Culling threshold: minimum tile area in square pixels.")
        var threshold: Double = 1.0

        @Option(help: "Renderer: cg, metal or both.")
        var renderer: String = "both"

        @Option(help: "Output folder. Files are spike-treemap-coregraphics.png and spike-treemap-metal.png.")
        var outDir: String = "."

        @Option(help: "Zoom root: 'root', 'huge' (largest folder with 100k+ children) or a node ID.")
        var zoom: String = "root"

        func run() throws {
            let n = try Spike.parseCount(nodes)
            let (w, h) = try Spike.parseSize(size)
            let p = Spike.prepare(nodes: n, seed: seed)
            let root: NodeID
            switch zoom {
            case "root": root = 0
            case "huge": root = Spike.hugeFolderTarget(p)?.folder ?? 0
            default:
                guard let id = UInt32(zoom), Int(id) < p.tree.count else { throw ValidationError("bad zoom root") }
                root = id
            }
            // The production path: the same `TreemapPipeline` frame the app shows.
            let (frame, frameMs) = Spike.time { Spike.frame(p, root: root, width: w, height: h, minArea: threshold) }
            let layout = frame.layout
            print("finalize: \(Spike.f(p.finalize.total)) ms, first frame at \(Spike.firstFrameSize.0)x\(Spike.firstFrameSize.1): \(Spike.f(p.firstFrameMs)) ms")
            print("frame: \(layout.rects.count) tiles in \(Spike.f(frameMs)) ms (layout \(Spike.f(frame.timing.layout)), raster \(Spike.f(frame.timing.raster)), indexes \(Spike.f(frame.timing.index)); threshold \(threshold) px^2, root \(root))")

            var cgPixels: [UInt32]?
            if renderer == "cg" || renderer == "both" {
                let path = (outDir as NSString).appendingPathComponent("spike-treemap-coregraphics.png")
                try Spike.writePNG(frame.image, to: path)
                cgPixels = Spike.pixels(of: frame.image)
                print("coregraphics -> \(path)")
            }
            if renderer == "metal" || renderer == "both" {
                let metal = try MetalTreemapRenderer()
                let (texture, t) = metal.render(layout, palette: p.palette)
                let pixels = metal.readPixels(texture)
                defer { pixels.deallocate() }
                let path = (outDir as NSString).appendingPathComponent("spike-treemap-metal.png")
                try Spike.writePNG(pixels: pixels, width: w, height: h, to: path)
                print("metal: shader compile \(Spike.f(metal.compileMilliseconds)) ms, render \(Spike.f(t.total)) ms (gpu \(Spike.f(t.gpu)) ms) -> \(path)")
                if let cg = cgPixels {
                    // Per-channel difference between the two renderers.
                    var differing = 0, maxDiff = 0, sum = 0
                    for i in 0 ..< w * h where cg[i] != pixels[i] {
                        differing += 1
                        for shift in [0, 8, 16] {
                            let d = abs(Int((cg[i] >> UInt32(shift)) & 0xFF) - Int((pixels[i] >> UInt32(shift)) & 0xFF))
                            maxDiff = max(maxDiff, d)
                            sum += d
                        }
                    }
                    print("diff cg vs metal: \(differing) of \(w * h) pixels differ (\(Spike.f(100 * Double(differing) / Double(w * h), 3))%), max channel diff \(maxDiff), mean abs diff over differing \(differing == 0 ? "0" : Spike.f(Double(sum) / Double(differing * 3)))")
                }
            }
        }
    }
}
