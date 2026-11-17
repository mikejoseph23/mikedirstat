import ArgumentParser
import CoreGraphics
import DirStatCore
import Dispatch
import Foundation
import ImageIO

/// Shared helpers for the treemap spike commands (synth, bench, render).
enum Spike {
    /// Parses "5M", "250k", "1000000".
    static func parseCount(_ s: String) throws -> Int {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        var mult = 1
        var digits = t
        if t.hasSuffix("m") { mult = 1_000_000; digits = String(t.dropLast()) }
        else if t.hasSuffix("k") { mult = 1_000; digits = String(t.dropLast()) }
        guard let v = Double(digits) else { throw ValidationError("bad count: \(s)") }
        return Int(v * Double(mult))
    }

    /// Parses "3000x1600".
    static func parseSize(_ s: String) throws -> (Int, Int) {
        let parts = s.lowercased().split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
            throw ValidationError("bad size: \(s) (expected WxH)")
        }
        return (w, h)
    }

    static func label(_ n: Int) -> String {
        n % 1_000_000 == 0 ? "\(n / 1_000_000)M" : (n % 1_000 == 0 ? "\(n / 1_000)k" : "\(n)")
    }

    @inline(__always) static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func ms(_ from: UInt64, _ to: UInt64 = now()) -> Double { Double(to - from) / 1e6 }

    /// Times `body` once, in milliseconds.
    static func time<T>(_ body: () throws -> T) rethrows -> (T, Double) {
        let t0 = now()
        let r = try body()
        return (r, ms(t0))
    }

    struct Samples {
        var values: [Double] = []
        mutating func add(_ v: Double) { values.append(v) }
        var median: Double {
            let s = values.sorted()
            guard !s.isEmpty else { return .nan }
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        var worst: Double { values.max() ?? .nan }
        var cell: String { String(format: "%.2f / %.2f", median, worst) }
    }

    static func f(_ v: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", v) }

    /// Writes an RGBA8 buffer (not freed) as PNG.
    static func writePNG(pixels: UnsafeMutablePointer<UInt32>, width: Int, height: Int, to path: String) throws {
        let copy = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)
        copy.update(from: pixels, count: width * height)
        try writePNG(CPUTreemapRenderer.makeImage(pixels: copy, width: width, height: height), to: path)
    }

    static func writePNG(_ image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw ValidationError("cannot create \(path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ValidationError("cannot write \(path)") }
    }

    /// Copies a CGImage's RGBA8 pixels (assumes the renderer's own format).
    static func pixels(of image: CGImage) -> [UInt32] {
        let data = image.dataProvider!.data! as Data
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// A synthetic tree with its size order and palette, built the way finalize would.
    struct Prepared {
        let tree: FileTree
        let stats: SyntheticTree.Stats
        let order: SizeOrder
        let palette: TreemapPalette
        let synthMs: Double
        let sizeOrderMs: Double
        let paletteMs: Double
    }

    static func prepare(nodes: Int, seed: UInt64, quiet: Bool = false) -> Prepared {
        let ((tree, stats), synthMs) = time { SyntheticTree.make(nodes: nodes, seed: seed) }
        let (order, orderMs) = time { SizeOrder(tree: tree) }
        let (palette, paletteMs) = time { TreemapPalette(tree: tree) }
        if !quiet {
            FileHandle.standardError.write("prepared \(label(nodes)) in \(f(synthMs, 0)) ms: \(stats)\n".data(using: .utf8)!)
        }
        return Prepared(tree: tree, stats: stats, order: order, palette: palette, synthMs: synthMs, sizeOrderMs: orderMs, paletteMs: paletteMs)
    }

    /// The largest folder with 100k+ children, and the deepest-ranked (smallest nonzero) file inside it.
    static func hugeFolderTarget(_ p: Prepared) -> (folder: NodeID, smallest: NodeID, rank: Int)? {
        guard let huge = p.stats.hugeFolders.max(by: { $0.children < $1.children }) else { return nil }
        let kids = p.order.sortedChildren(of: huge.id, in: p.tree)
        var rank = kids.count - 1
        while rank > 0 && p.tree.size[Int(kids[kids.startIndex + rank])] == 0 { rank -= 1 }
        return (huge.id, kids[kids.startIndex + rank], rank)
    }
}
