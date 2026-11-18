import Foundation

/// Deterministic xoshiro256** generator seeded through SplitMix64.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var s: (UInt64, UInt64, UInt64, UInt64)

    public init(seed: UInt64) {
        var x = seed
        func splitmix() -> UInt64 {
            x &+= 0x9E37_79B9_7F4A_7C15
            var z = x
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        s = (splitmix(), splitmix(), splitmix(), splitmix())
    }

    @inline(__always)
    public mutating func next() -> UInt64 {
        let result = ((s.1 &* 5) << 7 | (s.1 &* 5) >> 57) &* 9
        let t = s.1 << 17
        s.2 ^= s.0
        s.3 ^= s.1
        s.1 ^= s.2
        s.0 ^= s.3
        s.2 ^= t
        s.3 = (s.3 << 45) | (s.3 >> 19)
        return result
    }

    /// Uniform in [0, 1).
    @inline(__always) public mutating func unit() -> Double {
        Double(next() >> 11) * 0x1.0p-53
    }

    @inline(__always) public mutating func below(_ n: Int) -> Int {
        Int(next() % UInt64(max(n, 1)))
    }

    /// Standard normal (Box-Muller).
    public mutating func normal() -> Double {
        let u1 = max(unit(), 1e-300)
        let u2 = unit()
        return (-2 * Foundation.log(u1)).squareRoot() * Foundation.cos(2 * Double.pi * u2)
    }
}

/// Synthetic tree generator for the treemap spike.
///
/// Shape: heavy-tailed file sizes (log-normal per extension plus a Pareto tail), mixed depth
/// (bushy top levels, deep project chains), a few folders with 100k+ children, and 200
/// distinct extensions with Zipf popularity. Directories are listed in a random (seeded)
/// order, like a parallel scanner, and each listing is appended as one contiguous block.
public enum SyntheticTree {
    public struct Stats: Sendable, CustomStringConvertible {
        public var nodes = 0
        public var directories = 0
        public var files = 0
        public var maxDepth = 0
        public var maxChildren = 0
        public var hugeFolders: [(id: NodeID, children: Int)] = []
        public var extensionsUsed = 0
        public var totalBytes: UInt64 = 0
        public var depthHistogram: [Int] = []

        public var description: String {
            let huge = hugeFolders.map { "\($0.children)" }.joined(separator: ", ")
            return """
            nodes \(nodes), directories \(directories), files \(files), max depth \(maxDepth), \
            max children \(maxChildren), folders with 100k+ children: [\(huge)], extensions used \(extensionsUsed), \
            total \(totalBytes / 1_000_000_000) GB
            """
        }
    }

    /// 200 extension names; index 0 is "no extension".
    public static let extensionNames: [String] = {
        let real = [
            "", "jpg", "png", "gif", "heic", "mov", "mp4", "m4v", "mkv", "avi", "mp3", "m4a", "aac", "wav", "flac",
            "aiff", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "md", "rtf",
            "html", "htm", "css", "js", "ts", "tsx", "jsx", "json", "xml", "yaml", "yml", "plist", "strings", "nib",
            "storyboard", "xib", "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "o", "a", "dylib", "so", "py",
            "pyc", "rb", "go", "rs", "java", "class", "jar", "kt", "gradle", "sh", "zsh", "sql", "db", "sqlite",
            "log", "csv", "tsv", "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg", "ttf", "otf",
            "woff", "woff2", "svg", "ico", "icns", "psd", "ai", "sketch", "fig", "raw", "cr2", "nef", "dng", "tif",
            "tiff", "bmp", "webp", "car", "metallib", "bin", "dat", "tmp", "cache", "lock", "map", "wasm", "vmdk",
            "vdi", "qcow2", "tar", "emlx", "ipa", "aar", "pb", "onnx", "safetensors", "gguf", "npy", "parquet",
        ]
        var names = real
        var rng = SeededRandom(seed: 0xE47)
        let letters = Array("abcdefghijklmnopqrstuvwxyz".utf8)
        var seen = Set(names)
        while names.count < 200 {
            let len = 2 + rng.below(3)
            let s = String(decoding: (0 ..< len).map { _ in letters[rng.below(letters.count)] }, as: UTF8.self)
            if seen.insert(s).inserted { names.append(s) }
        }
        return names
    }()

    /// Median log10 bytes per extension (heavy tail is added on top).
    static let extensionMedianLog10: [Double] = {
        var rng = SeededRandom(seed: 0x5A11)
        let profile: [String: Double] = [
            "jpg": 6.3, "png": 5.0, "gif": 4.5, "heic": 6.3, "mov": 8.3, "mp4": 8.0, "m4v": 8.5, "mkv": 9.0, "avi": 8.5,
            "mp3": 6.7, "m4a": 6.7, "aac": 6.5, "wav": 7.5, "flac": 7.3, "aiff": 7.5, "pdf": 5.8, "dmg": 8.7,
            "iso": 9.3, "pkg": 8.0, "zip": 7.0, "gz": 6.5, "tgz": 7.0, "xz": 7.5, "7z": 7.5, "rar": 7.5, "tar": 7.8,
            "o": 4.8, "a": 6.0, "dylib": 6.5, "so": 6.0, "db": 6.5, "sqlite": 6.5, "log": 5.0, "vmdk": 9.8,
            "vdi": 9.8, "qcow2": 9.8, "psd": 7.3, "raw": 7.3, "cr2": 7.4, "nef": 7.4, "dng": 7.4, "tif": 7.0,
            "tiff": 7.0, "car": 6.5, "metallib": 6.0, "ipa": 8.0, "onnx": 8.5, "safetensors": 9.5, "gguf": 9.6,
            "npy": 7.5, "parquet": 7.5, "emlx": 4.4, "cache": 4.2, "pyc": 3.8, "class": 3.6, "jar": 6.0,
            "swift": 3.8, "js": 4.0, "ts": 3.7, "json": 3.5, "h": 3.6, "c": 4.0, "m": 4.0, "txt": 3.3,
        ]
        return extensionNames.map { profile[$0] ?? (3.0 + 2.5 * rng.unit()) }
    }()

    /// Fractions of the node budget given to folders with 100k+ children.
    static func hugeFolderFractions(nodes: Int) -> [Double] {
        if nodes >= 8_000_000 { return [0.1, 0.03, 0.02, 0.012] }
        if nodes >= 2_000_000 { return [0.08, 0.05, 0.03, 0.02] }
        if nodes >= 500_000 { return [0.15, 0.10] }
        if nodes >= 1_000 { return [0.1] }
        return []
    }

    public static func make(nodes: Int, seed: UInt64) -> (FileTree, Stats) {
        precondition(nodes >= 1)
        var rng = SeededRandom(seed: seed)
        let extCount = extensionNames.count

        // Zipf popularity over a seeded permutation of extensions 1..<200.
        var popOrder = Array(1 ..< extCount)
        popOrder.shuffle(using: &rng)
        var cumulative = [Double](repeating: 0, count: popOrder.count)
        var acc = 0.0
        for k in 0 ..< popOrder.count {
            // Big media and disk-image types are common by name but rare by count.
            let m = extensionMedianLog10[popOrder[k]]
            let damp = m >= 7.5 ? 0.01 : (m >= 6.5 ? 0.1 : 1.0)
            acc += damp / Foundation.pow(Double(k + 1), 1.05)
            cumulative[k] = acc
        }
        func pickExtension(_ rng: inout SeededRandom) -> UInt16 {
            if rng.unit() < 0.04 { return 0 }
            let r = rng.unit() * acc
            var lo = 0, hi = cumulative.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if cumulative[mid] < r { lo = mid + 1 } else { hi = mid }
            }
            return UInt16(popOrder[lo])
        }
        let medians = extensionMedianLog10
        func fileSize(_ e: UInt16, _ rng: inout SeededRandom) -> UInt64 {
            if rng.unit() < 0.02 { return 0 }
            var log10 = medians[Int(e)] + 0.6 * rng.normal()
            if rng.unit() < 0.001 { log10 += 1.0 + 2.0 * rng.unit() }  // Pareto-ish tail
            let bytes = Foundation.pow(10.0, min(log10, 11.0))
            let blocks = UInt64((bytes / 4096).rounded(.up))
            return max(blocks, 1) * 4096
        }

        let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789_-".utf8)
        var nameBuf = [UInt8](repeating: 0, count: 300)
        func makeName(_ rng: inout SeededRandom, ext: UInt16, isDir: Bool) -> ArraySlice<UInt8> {
            let len = 3 + rng.below(isDir ? 10 : 12)
            for i in 0 ..< len { nameBuf[i] = letters[rng.below(26 + (i == 0 ? 0 : 12))] }
            var n = len
            if !isDir && ext != 0 {
                nameBuf[n] = UInt8(ascii: ".")
                n += 1
                for b in extensionNames[Int(ext)].utf8 { nameBuf[n] = b; n += 1 }
            }
            return nameBuf[0 ..< n]
        }

        let tree = FileTree(rootName: "synthetic", extensions: extensionNames, reserveNodes: nodes, reserveNameBytes: nodes * 14)
        var stats = Stats()
        var hugePlan = hugeFolderFractions(nodes: nodes).map { max(Int(Double(nodes) * $0), 1) }
        let hugeAt = [20, 200, 2_000, 5_000]
        let hugeExts: [UInt16] = ["jpg", "emlx", "cache", "o"].map { UInt16(extensionNames.firstIndex(of: $0)!) }

        struct Pending { var id: NodeID; var depth: Int; var chain: Int }
        var frontier: [Pending] = [Pending(id: 0, depth: 0, chain: 0)]
        var listed = 0
        let now = UInt32(1_763_000_000)

        while !frontier.isEmpty {
            // Random arrival order, like a parallel scanner.
            let pick = rng.below(frontier.count)
            let dir = frontier[pick]
            frontier.swapAt(pick, frontier.count - 1)
            frontier.removeLast()

            var budget = nodes - tree.count
            tree.beginChildren(of: dir.id)
            defer { listed += 1 }
            if budget <= 0 { tree.endChildren(); continue }

            // A folder with 100k+ children, planted at fixed listing counts.
            if !hugePlan.isEmpty, dir.depth >= 2, listed >= hugeAt[min(stats.hugeFolders.count, hugeAt.count - 1)] {
                let want = min(hugePlan.removeFirst(), budget)
                let e = hugeExts[stats.hugeFolders.count % hugeExts.count]
                for _ in 0 ..< want {
                    tree.appendChild(name: makeName(&rng, ext: e, isDir: false), isDirectory: false,
                                     size: fileSize(e, &rng), ext: e, mtime: now - UInt32(rng.below(150_000_000)))
                }
                tree.endChildren()
                stats.hugeFolders.append((dir.id, want))
                continue
            }

            // Files: log-normal count, median about 6, capped.
            var files = Int(Foundation.exp(Foundation.log(6.0) + 1.3 * rng.normal()).rounded())
            files = min(max(files, 0), 5_000)
            // Subdirectories: bushy at the top, about 1.3 per directory below, deep chains.
            var subdirs: Int
            var chain = 0
            if dir.chain > 0 {
                subdirs = 1
                chain = dir.chain - 1
                files = min(files, 4)
            } else if dir.depth == 0 {
                subdirs = 14
            } else if dir.depth == 1 {
                subdirs = 6 + rng.below(10)
            } else if dir.depth >= 45 {
                subdirs = 0
            } else {
                let r = rng.unit()
                subdirs = r < 0.35 ? 0 : (r < 0.6 ? 1 : (r < 0.8 ? 2 : (r < 0.95 ? 3 + rng.below(4) : 7 + rng.below(25))))
                if rng.unit() < 0.01 { chain = 10 + rng.below(25) }
            }

            budget = nodes - tree.count
            let total = min(files + subdirs, budget)
            // Interleave files and directories in arrival order (not sorted).
            var dirsLeft = min(subdirs, total)
            var filesLeft = total - dirsLeft
            while dirsLeft + filesLeft > 0 {
                let takeDir = dirsLeft > 0 && (filesLeft == 0 || rng.below(dirsLeft + filesLeft) < dirsLeft)
                if takeDir {
                    let id = tree.appendChild(name: makeName(&rng, ext: 0, isDir: true), isDirectory: true,
                                              size: 0, ext: 0, mtime: now - UInt32(rng.below(150_000_000)))
                    frontier.append(Pending(id: id, depth: dir.depth + 1, chain: chain))
                    dirsLeft -= 1
                } else {
                    let e = pickExtension(&rng)
                    tree.appendChild(name: makeName(&rng, ext: e, isDir: false), isDirectory: false,
                                     size: fileSize(e, &rng), ext: e, mtime: now - UInt32(rng.below(150_000_000)))
                    filesLeft -= 1
                }
            }
            tree.endChildren()
        }
        tree.rollUp()

        // Stats.
        stats.nodes = tree.count
        var depth = [UInt16](repeating: 0, count: tree.count)
        var extSeen = [Bool](repeating: false, count: extCount)
        for i in 0 ..< tree.count {
            if i > 0 { depth[i] = depth[Int(tree.parent[i])] + 1 }
            let d = Int(depth[i])
            if d >= stats.depthHistogram.count { stats.depthHistogram.append(contentsOf: repeatElement(0, count: d - stats.depthHistogram.count + 1)) }
            stats.depthHistogram[d] += 1
            stats.maxDepth = max(stats.maxDepth, d)
            if tree.isDirectory(NodeID(i)) {
                stats.directories += 1
                stats.maxChildren = max(stats.maxChildren, Int(tree.childCount[i]))
            } else {
                stats.files += 1
                extSeen[Int(tree.ext[i])] = true
            }
        }
        stats.extensionsUsed = extSeen.filter { $0 }.count
        stats.totalBytes = tree.size[0]
        return (tree, stats)
    }
}
