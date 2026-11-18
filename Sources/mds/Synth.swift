import ArgumentParser
import DirStatCore
import Foundation

extension MDS {
    struct Synth: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "synth",
            abstract: "Generate synthetic directory trees (deterministic from a seed) and report shape, memory and sizeOrder build time."
        )

        @Option(help: "Comma-separated node counts, e.g. 1M,5M,10M.")
        var nodes: String = "1M,5M,10M"

        @Option(help: "Random seed.")
        var seed: UInt64 = 42

        @Option(help: "sizeOrder build repetitions (median and worst are reported).")
        var runs: Int = 5

        func run() throws {
            let counts = try nodes.split(separator: ",").map { try Spike.parseCount(String($0)) }
            print("## Synthetic trees (seed \(seed))\n")
            print("| Nodes | Generate ms | Dirs | Files | Max depth | Max children | 100k+ folders | Extensions | Total GB |")
            print("|---|---|---|---|---|---|---|---|---|")
            var memRows: [String] = []
            var finalizeRows: [String] = []
            var orderRows: [String] = []
            var depthRows: [String] = []
            for n in counts {
                let ((tree, stats), genMs) = Spike.time { SyntheticTree.make(nodes: n, seed: seed) }
                let huge = stats.hugeFolders.map { Spike.label($0.children) }.joined(separator: ", ")
                print("| \(Spike.label(n)) | \(Spike.f(genMs, 0)) | \(stats.directories) | \(stats.files) | \(stats.maxDepth) | \(stats.maxChildren) | \(huge) | \(stats.extensionsUsed) | \(stats.totalBytes / 1_000_000_000) |")

                var parallel = Spike.Samples(), serial = Spike.Samples()
                var order: SizeOrder?
                for _ in 0 ..< runs {
                    let (o, t) = Spike.time { SizeOrder(tree: tree, parallel: true) }
                    parallel.add(t)
                    order = o
                }
                for _ in 0 ..< max(runs / 2, 1) {
                    let (_, t) = Spike.time { SizeOrder(tree: tree, parallel: false) }
                    serial.add(t)
                }
                let breakdown = tree.memoryBreakdown()
                let storeBytes = breakdown.reduce(0) { $0 + $1.bytes }
                let orderBytes = order!.bytes
                let perNode = { (b: Int) in Spike.f(Double(b) / Double(tree.count)) }
                let arena = breakdown.first { $0.name == "nameArena" }!.bytes
                memRows.append("| \(Spike.label(n)) | \(perNode(storeBytes - arena)) | \(perNode(arena)) | \(perNode(storeBytes)) | \(perNode(orderBytes)) | \(perNode(storeBytes + orderBytes)) | \(Spike.f(Double(storeBytes + orderBytes) / 1e6, 0)) |")
                orderRows.append("| \(Spike.label(n)) | \(parallel.cell) | \(serial.cell) |")
                if ProcessInfo.processInfo.environment["MDS_DEBUG"] != nil {
                    for (name, b) in breakdown { print("  \(name): \(b) bytes, \(Spike.f(Double(b) / Double(tree.count))) B/node") }
                    var totals = [UInt64](repeating: 0, count: tree.extensions.count)
                    var counts = [Int](repeating: 0, count: tree.extensions.count)
                    for i in 0 ..< tree.count where !tree.isDirectory(NodeID(i)) {
                        totals[Int(tree.ext[i])] += tree.size[i]
                        counts[Int(tree.ext[i])] += 1
                    }
                    for e in totals.indices.sorted(by: { totals[$0] > totals[$1] }).prefix(12) {
                        print("  .\(tree.extensions[e]): \(totals[e] / 1_000_000_000) GB, \(counts[e]) files")
                    }
                }
                let ft = tree.finalize()
                finalizeRows.append("| \(Spike.label(n)) | \(Spike.f(ft.total)) | \(Spike.f(ft.hardLinks)) | \(Spike.f(ft.sizeOrder)) | \(Spike.f(ft.extensionStats)) |")
                let hist = stats.depthHistogram.enumerated().filter { $0.offset % 5 == 0 || $0.offset == stats.maxDepth }
                    .map { "d\($0.offset):\($0.element)" }.joined(separator: " ")
                depthRows.append("- \(Spike.label(n)): \(hist)")
            }
            print("\n## Bytes per node\n")
            print("| Nodes | Columns B/node | Name arena B/node | Store B/node | sizeOrder B/node | Total B/node | Total MB |")
            print("|---|---|---|---|---|---|---|")
            memRows.forEach { print($0) }
            print("\n## sizeOrder build, ms (median / worst)\n")
            print("| Nodes | Parallel | Serial |")
            print("|---|---|---|")
            orderRows.forEach { print($0) }
            print("\n## Production finalize (FileTree.finalize), ms\n")
            print("| Nodes | Total | Hard links | sizeOrder | Extension stats |")
            print("|---|---|---|---|---|")
            finalizeRows.forEach { print($0) }
            print("\n## Depth histogram (every 5th level)\n")
            depthRows.forEach { print($0) }
        }
    }
}
