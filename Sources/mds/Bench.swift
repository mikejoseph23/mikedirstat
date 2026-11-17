import ArgumentParser
import CoreGraphics
import DirStatCore
import Foundation

extension MDS {
    struct Bench: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "bench",
            abstract: "Benchmark treemap layout and rendering (Core Graphics and Metal) on synthetic trees. Prints markdown tables."
        )

        @Option(help: "Comma-separated node counts.")
        var nodes: String = "1M,5M,10M"

        @Option(help: "Comma-separated image sizes in pixels.")
        var sizes: String = "1500x800,3000x1600,5000x2800"

        @Option(help: "Timed runs per measurement (median and worst are reported).")
        var runs: Int = 20

        @Option(help: "Culling threshold: minimum tile area in square pixels.")
        var threshold: Double = 1.0

        @Option(help: "Random seed.")
        var seed: UInt64 = 42

        @Option(help: "Comma-separated sections: matrix, parallel, cull, zoom, lookup, hit, highlight, resize (default all).")
        var sections: String = "matrix,parallel,cull,zoom,lookup,hit,highlight,resize"

        func run() throws {
            let counts = try nodes.split(separator: ",").map { try Spike.parseCount(String($0)) }
            let dims = try sizes.split(separator: ",").map { try Spike.parseSize(String($0)) }
            let want = Set(sections.split(separator: ",").map(String.init))
            let metal = try MetalTreemapRenderer()
            let cpu = CPUTreemapRenderer()

            printMachine(metal)
            print("Runs per cell: \(runs) (after 2 warm-up runs). Cells are median / worst, in ms. Threshold \(threshold) px^2 unless noted. Seed \(seed).\n")

            var out: [String: [String]] = [:]
            func emit(_ section: String, _ line: String) { out[section, default: []].append(line) }

            var finalizeRows: [String] = []
            for n in counts {
                let p = Spike.prepare(nodes: n, seed: seed)
                let label = Spike.label(n)

                // Finalize-like steps that feed the first render.
                var orderS = Spike.Samples(), palS = Spike.Samples()
                for _ in 0 ..< 5 {
                    orderS.add(Spike.time { SizeOrder(tree: p.tree) }.1)
                    palS.add(Spike.time { TreemapPalette(tree: p.tree) }.1)
                }

                if want.contains("matrix") {
                    for (w, h) in dims {
                        var layoutS = Spike.Samples(), cgS = Spike.Samples(), cgRaster = Spike.Samples()
                        var mtlS = Spike.Samples(), mtlGPU = Spike.Samples(), sumCG = Spike.Samples(), sumMTL = Spike.Samples()
                        var tiles = 0
                        for i in 0 ..< runs + 2 {
                            let (layout, lt) = Spike.time {
                                SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: w, height: h, minArea: threshold)
                            }
                            let (_, ct) = cpu.render(layout, palette: p.palette)
                            let (_, mt) = metal.render(layout, palette: p.palette)
                            tiles = layout.rects.count
                            if i < 2 { continue }
                            layoutS.add(lt); cgS.add(ct.total); cgRaster.add(ct.raster)
                            mtlS.add(mt.total); mtlGPU.add(mt.gpu)
                            sumCG.add(lt + ct.total); sumMTL.add(lt + mt.total)
                        }
                        emit("matrix", "| \(label) | \(w)x\(h) | \(tiles) | \(layoutS.cell) | \(cgS.cell) | \(cgRaster.cell) | \(mtlS.cell) | \(mtlGPU.cell) | \(sumCG.cell) | \(sumMTL.cell) |")
                    }
                }

                // Most of the remaining sections use the budget resolution.
                let (bw, bh) = (3000, 1600)
                let baseLayout = SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: bw, height: bh, minArea: threshold)
                let firstRender = Spike.time { _ = cpu.render(baseLayout, palette: p.palette) }.1
                let layoutOnce = Spike.time { _ = SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: bw, height: bh, minArea: threshold) }.1
                finalizeRows.append("| \(label) | \(orderS.cell) | \(palS.cell) | \(Spike.f(layoutOnce)) | \(Spike.f(firstRender)) | \(Spike.f(orderS.median + palS.median + layoutOnce + firstRender)) |")

                if want.contains("parallel") {
                    for (w, h) in dims {
                        var ser = Spike.Samples(), par = Spike.Samples()
                        var same = true
                        for _ in 0 ..< 5 {
                            let (a, ta) = Spike.time { SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: w, height: h, minArea: threshold, parallel: false) }
                            let (b, tb) = Spike.time { SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: w, height: h, minArea: threshold, parallel: true) }
                            ser.add(ta); par.add(tb)
                            same = same && a.rects.count == b.rects.count && Set(a.rects.map(\.node)) == Set(b.rects.map(\.node))
                        }
                        emit("parallel", "| \(label) | \(w)x\(h) | \(Spike.f(ser.median)) | \(Spike.f(par.median)) | \(Spike.f(ser.median / par.median, 1))x | \(same ? "yes" : "NO") |")
                    }
                }

                if want.contains("cull") {
                    for t in [0.0, 0.25, 1.0, 4.0, 9.0] {
                        var ls = Spike.Samples(), cs = Spike.Samples(), ms = Spike.Samples()
                        var layout: TreemapLayout?
                        for _ in 0 ..< 5 {
                            let (l, lt) = Spike.time { SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: bw, height: bh, minArea: t) }
                            ls.add(lt)
                            cs.add(cpu.render(l, palette: p.palette).1.total)
                            ms.add(metal.render(l, palette: p.palette).1.total)
                            layout = l
                        }
                        let st = layout!.stats
                        emit("cull", "| \(label) | \(t == 0 ? "none" : Spike.f(t)) | \(layout!.rects.count) | \(st.files) | \(st.culledFolders) | \(st.remainders) | \(st.emptyFolders) | \(st.culledChildren) | \(Spike.f(ls.median)) | \(Spike.f(cs.median)) | \(Spike.f(ms.median)) |")
                    }
                }

                if want.contains("zoom") {
                    var roots: [(String, NodeID)] = []
                    // Largest top-level folder.
                    if let top = p.order.sortedChildren(of: 0, in: p.tree).first(where: { p.tree.isDirectory($0) }) {
                        roots.append(("largest top-level folder", top))
                    }
                    // A mid-depth folder: the largest folder at depth 5 by item count.
                    var best: NodeID = 0, bestCount: UInt32 = 0
                    for i in 1 ..< p.tree.count where p.tree.isDirectory(NodeID(i)) && p.tree.itemCount[i] > bestCount {
                        if (p.tree.path(from: 0, to: NodeID(i))?.count ?? 0) == 6 { best = NodeID(i); bestCount = p.tree.itemCount[i] }
                    }
                    if best != 0 { roots.append(("depth-5 folder", best)) }
                    if let huge = Spike.hugeFolderTarget(p) { roots.append(("folder with \(Spike.label(Int(p.tree.childCount[Int(huge.folder)]))) children", huge.folder)) }
                    for (name, root) in roots {
                        var ls = Spike.Samples(), cs = Spike.Samples(), ms = Spike.Samples()
                        var tiles = 0
                        for i in 0 ..< runs + 2 {
                            let (l, lt) = Spike.time { SquarifiedLayout.layout(tree: p.tree, order: p.order, root: root, width: bw, height: bh, minArea: threshold) }
                            let ct = cpu.render(l, palette: p.palette).1.total
                            let mt = metal.render(l, palette: p.palette).1.total
                            tiles = l.rects.count
                            if i < 2 { continue }
                            ls.add(lt); cs.add(ct); ms.add(mt)
                        }
                        emit("zoom", "| \(label) | \(name) | \(p.tree.itemCount[Int(root)]) | \(tiles) | \(ls.cell) | \(cs.cell) | \(ms.cell) |")
                    }
                }

                if want.contains("lookup") {
                    if let huge = Spike.hugeFolderTarget(p) {
                        var s = Spike.Samples()
                        var rect: (x: Double, y: Double, w: Double, h: Double)?
                        for _ in 0 ..< runs {
                            let (r, t) = Spike.time { SquarifiedLayout.exactRect(tree: p.tree, order: p.order, root: 0, width: bw, height: bh, node: huge.smallest) }
                            s.add(t); rect = r
                        }
                        let area = rect.map { $0.w * $0.h } ?? 0
                        emit("lookup", "| \(label) | smallest file in the \(Spike.label(Int(p.tree.childCount[Int(huge.folder)]))) folder (rank \(huge.rank)) | \(s.cell) | \(String(format: "%.2e", area)) px^2 |")
                        // Same lookup with the folder as the zoom root.
                        var z = Spike.Samples()
                        for _ in 0 ..< runs {
                            z.add(Spike.time { _ = SquarifiedLayout.exactRect(tree: p.tree, order: p.order, root: huge.folder, width: bw, height: bh, node: huge.smallest) }.1)
                        }
                        emit("lookup", "| \(label) | same, zoomed to that folder | \(z.cell) | |")
                    }
                    // Random files.
                    var rng = SeededRandom(seed: seed &+ 7)
                    var s = Spike.Samples()
                    var mismatches = 0, checked = 0
                    for _ in 0 ..< 1_000 {
                        var id: NodeID
                        repeat { id = NodeID(1 + rng.below(p.tree.count - 1)) } while p.tree.isDirectory(id)
                        let (r, t) = Spike.time { SquarifiedLayout.exactRect(tree: p.tree, order: p.order, root: 0, width: bw, height: bh, node: id) }
                        s.add(t)
                        _ = r
                    }
                    // Cross-check: exact lookup equals the drawn tile for drawn files.
                    for tile in baseLayout.rects.prefix(2_000) where tile.kind == .file {
                        checked += 1
                        if let r = SquarifiedLayout.exactRect(tree: p.tree, order: p.order, root: 0, width: bw, height: bh, node: tile.node) {
                            if abs(Float(r.x) - tile.x) > 1e-3 || abs(Float(r.y) - tile.y) > 1e-3 || abs(Float(r.w) - tile.w) > 1e-3 || abs(Float(r.h) - tile.h) > 1e-3 { mismatches += 1 }
                        } else { mismatches += 1 }
                    }
                    emit("lookup", "| \(label) | 1,000 random files | \(s.cell) | \(mismatches) of \(checked) drawn tiles mismatched |")
                }

                if want.contains("hit") {
                    var build = Spike.Samples()
                    var index: TreemapHitIndex?
                    for _ in 0 ..< runs { let (ix, t) = Spike.time { TreemapHitIndex(layout: baseLayout) }; build.add(t); index = ix }
                    var rng = SeededRandom(seed: seed &+ 11)
                    var q = Spike.Samples()
                    var depthSum = 0, misses = 0
                    for _ in 0 ..< 100_000 {
                        let x = Float(rng.unit() * Double(bw)), y = Float(rng.unit() * Double(bh))
                        let t0 = Spike.now()
                        let node = index!.node(x: x, y: y, in: baseLayout)
                        let path = node.flatMap { p.tree.path(from: 0, to: $0) }
                        q.add(Spike.ms(t0) * 1000)
                        if let path { depthSum += path.count } else { misses += 1 }
                    }
                    emit("hit", "| \(label) | \(baseLayout.rects.count) | \(build.cell) | \(Spike.f(Double(index!.bytes) / 1e6, 1)) | \(Spike.f(q.median, 2)) / \(Spike.f(q.worst, 1)) | \(misses) |")
                }

                if want.contains("highlight") {
                    // Extension with the most drawn tiles, and the one with the most bytes.
                    var tileCount = [Int](repeating: 0, count: p.tree.extensions.count)
                    for r in baseLayout.rects where r.kind == .file { tileCount[Int(r.ext)] += 1 }
                    let byTiles = UInt16(tileCount.indices.max { tileCount[$0] < tileCount[$1] }!)
                    var bytes = [UInt64](repeating: 0, count: p.tree.extensions.count)
                    for i in 0 ..< p.tree.count where !p.tree.isDirectory(NodeID(i)) { bytes[Int(p.tree.ext[i])] += p.tree.size[i] }
                    let byBytes = UInt16(bytes.indices.max { bytes[$0] < bytes[$1] }!)
                    let overlay = UnsafeMutablePointer<UInt32>.allocate(capacity: bw * bh)
                    defer { overlay.deallocate() }
                    for e in Set([byTiles, byBytes]) {
                        var fs = Spike.Samples(), ds = Spike.Samples(), ts = Spike.Samples()
                        var matched = 0
                        for _ in 0 ..< runs {
                            let (tiles, ft) = Spike.time { TreemapHighlight.matchingTiles(baseLayout, ext: e) }
                            let dt = Spike.time { TreemapHighlight.drawOverlay(baseLayout, tiles: tiles, into: overlay) }.1
                            fs.add(ft); ds.add(dt); ts.add(ft + dt); matched = tiles.count
                        }
                        emit("highlight", "| \(label) | .\(p.tree.extensions[Int(e)]) | \(matched) | \(fs.cell) | \(ds.cell) | \(ts.cell) |")
                    }
                }

                if want.contains("resize") {
                    // Drag from 3000x1600 to 2400x1300 over 30 frames, scaling the stale image each frame.
                    let (stale, _) = cpu.render(baseLayout, palette: p.palette)
                    var frame = Spike.Samples()
                    let ctxSpace = CGColorSpace(name: CGColorSpace.sRGB)!
                    for f in 1 ... 30 {
                        let w = 3000 - 20 * f, h = 1600 - 10 * f
                        let t0 = Spike.now()
                        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: ctxSpace,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                        ctx.interpolationQuality = .medium
                        ctx.draw(stale, in: CGRect(x: 0, y: 0, width: w, height: h))
                        _ = ctx.makeImage()
                        frame.add(Spike.ms(t0))
                    }
                    var settleCG = Spike.Samples(), settleMTL = Spike.Samples()
                    for i in 0 ..< runs {
                        let w = 2400 + (i % 5) * 7, h = 1300 + (i % 3) * 5
                        let t0 = Spike.now()
                        let l = SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: w, height: h, minArea: threshold)
                        _ = cpu.render(l, palette: p.palette)
                        settleCG.add(Spike.ms(t0))
                        let t1 = Spike.now()
                        let l2 = SquarifiedLayout.layout(tree: p.tree, order: p.order, root: 0, width: w, height: h, minArea: threshold)
                        _ = metal.render(l2, palette: p.palette)
                        settleMTL.add(Spike.ms(t1))
                    }
                    emit("resize", "| \(label) | \(frame.cell) | \(settleCG.cell) | \(settleMTL.cell) |")
                }
            }

            print("## Finalize steps feeding the first render (3000x1600)\n")
            print("| Nodes | sizeOrder build | Palette (extension totals) | Layout | First CG render (cold) | Sum |")
            print("|---|---|---|---|---|---|")
            finalizeRows.forEach { print($0) }
            let headers: [(String, String, String)] = [
                ("matrix", "Layout and render matrix", "| Nodes | Size | Tiles | Layout | CG total | CG raster only | Metal (upload + submit/wait) | Metal GPU | Layout + CG | Layout + Metal |\n|---|---|---|---|---|---|---|---|---|---|"),
                ("parallel", "Layout: serial against parallel (median of 5)", "| Nodes | Size | Serial ms | Parallel ms | Speedup | Same tiles |\n|---|---|---|---|---|---|"),
                ("cull", "Culling threshold sweep at 3000x1600 (median of 5)", "| Nodes | Min area px^2 | Tiles drawn | Files | Culled folders | Remainders | Empty folders | Nodes folded away | Layout ms | CG ms | Metal ms |\n|---|---|---|---|---|---|---|---|---|---|---|"),
                ("zoom", "Zoom: layout and render rooted at a subfolder, 3000x1600", "| Nodes | Zoom root | Items under root | Tiles | Layout | CG | Metal |\n|---|---|---|---|---|---|---|"),
                ("lookup", "Exact rectangle lookup by walking the layout along the path (P1-18, P2-12), 3000x1600", "| Nodes | Target | ms (median / worst) | Notes |\n|---|---|---|---|"),
                ("hit", "Hit testing (100,000 random points, 3000x1600)", "| Nodes | Tiles | Index build ms | Index MB | Query + path, microseconds (median / worst) | Misses |\n|---|---|---|---|---|---|"),
                ("highlight", "Extension highlight overlay, 3000x1600", "| Nodes | Extension | Tiles matched | Filter | Overlay raster | Total |\n|---|---|---|---|---|---|"),
                ("resize", "Live resize (3000x1600 dragged to about 2400x1300)", "| Nodes | Per-frame stale-image scale (CG) | Settle: layout + CG | Settle: layout + Metal |\n|---|---|---|---|"),
            ]
            for (key, title, header) in headers {
                guard let rows = out[key] else { continue }
                print("\n## \(title)\n")
                print(header)
                rows.forEach { print($0) }
            }
        }

        func printMachine(_ metal: MetalTreemapRenderer) {
            func sysctlString(_ name: String) -> String {
                var size = 0
                sysctlbyname(name, nil, &size, nil, 0)
                var buf = [CChar](repeating: 0, count: max(size, 1))
                sysctlbyname(name, &buf, &size, nil, 0)
                return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            func sysctlInt(_ name: String) -> Int {
                var v: Int64 = 0
                var size = MemoryLayout<Int64>.size
                sysctlbyname(name, &v, &size, nil, 0)
                return Int(v)
            }
            let info = ProcessInfo.processInfo
            print("## Machine\n")
            print("- Chip: \(sysctlString("machdep.cpu.brand_string")), \(info.processorCount) cores (\(sysctlInt("hw.perflevel0.physicalcpu")) performance + \(sysctlInt("hw.perflevel1.physicalcpu")) efficiency), \(info.physicalMemory / 1_073_741_824) GB RAM")
            print("- GPU: \(metal.device.name); Metal shader compiled from source at runtime in \(Spike.f(metal.compileMilliseconds)) ms")
            print("- macOS \(info.operatingSystemVersionString)")
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            print("- Taken \(df.string(from: Date()))\n")
        }
    }
}
