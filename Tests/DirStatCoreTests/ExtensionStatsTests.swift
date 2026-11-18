import XCTest
@testable import DirStatCore

/// Milestone 6: `ExtensionStats` and the extension rule as the scanner applies it (P1-53).
/// `ExtensionRuleTests` in `CoreModelTests.swift` holds the table of names for the rule itself;
/// these tests run real names through a real scan and check the statistics built from them.
@MainActor
final class ExtensionStatsTests: XCTestCase {
    /// Name, expected bucket (nil is "no extension"). Sized `(index + 1)` blocks so every file
    /// has its own allocated size.
    static let names: [(String, String?)] = [
        ("a.JPG", "jpg"), ("b.jpg", "jpg"), ("c.Jpg", "jpg"),          // case folding: one bucket
        ("noext", nil), ("README", nil), ("trail.", nil),              // no extension
        (".bashrc", nil), (".config.json", "json"),                    // dotfiles
        ("archive.tar.gz", "gz"), ("multi.part.name.txt", "txt"),      // multi-dot names: last one wins
        ("v1.2", nil), ("build.123", nil), ("x.123a", "123a"),         // digit-only suffix is not an extension
        ("y.7z", "7z"),
        ("len16.abcdefghijklmnop", "abcdefghijklmnop"),                // 16 characters
        ("len17.abcdefghijklmnopq", nil),                              // 17 characters
        ("sp.ab c", nil), ("Report.final draft", nil),                 // whitespace in the suffix
        ("..a", "a"), ("a..b", "b"),
    ]

    func testExtensionBucketsFromARealScan() throws {
        let t = TempTree()
        for (i, (name, _)) in ExtensionStatsTests.names.enumerated() { t.file(name, bytes: (i + 1) * 4096) }
        // Things that are never counted as files: a folder with an extension-like name, symlinks,
        // and a hard link that is not the owner (counted as a file, zero bytes).
        t.dir("folder.txt")
        t.symlink("noext", "link.jpg")
        t.hardLink("a.JPG", "zz-hardlink.jpg")
        let (s, r) = try runScan(t.root)
        let tree = s.tree
        let stats = try XCTUnwrap(tree.extensionStats)

        var wantBytes: [String: UInt64] = [:], wantFiles: [String: UInt64] = [:]
        for (i, (name, ext)) in ExtensionStatsTests.names.enumerated() {
            let key = ext ?? ""
            let n = try XCTUnwrap(tree.node(atPath: t.path(name)), name)
            XCTAssertEqual(tree.ext[Int(n)], ext.flatMap { tree.extensionTable.id(of: $0) } ?? 0, "bucket of \(name)")
            wantBytes[key, default: 0] += UInt64((i + 1) * 4096)
            wantFiles[key, default: 0] += 1
        }
        wantFiles["jpg", default: 0] += 1  // the non-owner hard link: a file, no bytes
        for (key, files) in wantFiles {
            let id = key.isEmpty ? 0 : try XCTUnwrap(tree.extensionTable.id(of: key), key)
            XCTAssertEqual(stats.files[Int(id)], files, "files in \(key.isEmpty ? "(no extension)" : key)")
            XCTAssertEqual(stats.bytes[Int(id)], wantBytes[key], "bytes in \(key.isEmpty ? "(no extension)" : key)")
        }
        XCTAssertEqual(stats.totalFiles, UInt64(ExtensionStatsTests.names.count + 1), "folders and symlinks are not counted")
        XCTAssertEqual(stats.totalBytes, r.totalAllocated, "regular file bytes add up to the root total")
        XCTAssertEqual(tree.ext[Int(try XCTUnwrap(tree.node(atPath: t.path("folder.txt"))))], 0)
        XCTAssertEqual(tree.ext[Int(try XCTUnwrap(tree.node(atPath: t.path("link.jpg"))))], 0)
        XCTAssertNil(tree.extensionTable.id(of: "2"), "digit-only suffixes never become extensions")
        XCTAssertNil(tree.extensionTable.id(of: "abcdefghijklmnopq"))
        // Ranked by bytes, ties by ID; the palette follows the ranking.
        let ranked = stats.ranked
        for (a, b) in zip(ranked, ranked.dropFirst()) { XCTAssertGreaterThanOrEqual(stats.bytes[Int(a)], stats.bytes[Int(b)]) }
        for (rank, id) in ranked.enumerated() { XCTAssertEqual(Int(stats.paletteSlot[Int(id)]), min(rank, ExtensionStats.paletteSlotCount)) }
    }

    /// Extension of the raw bytes the scanner sees, including names that are not valid UTF-8.
    func testRawByteNamesAndAnExtraRuleCases() {
        let cases: [([UInt8], String?)] = [
            (Array("UPPER.TXT".utf8), "txt"),
            ([0x78, 0x2E, 0xFF, 0xFE], nil),                  // invalid UTF-8 suffix: no letters, not an extension
            ([0xFF, 0x2E, 0x70, 0x6E, 0x67], "png"),          // invalid bytes before the dot do not matter
            (Array("x.ab\u{00A0}c".utf8), nil),               // no-break space is whitespace
            (Array("x.\u{3000}".utf8), nil),                  // ideographic space
            (Array("é.É".utf8), "é"),                         // case folding beyond ASCII
            (Array("x.1\u{0661}".utf8), nil),                 // digits only (ASCII and Arabic-Indic), no letter
            (Array("x.a\u{0661}".utf8), "a\u{0661}"),
        ]
        for (bytes, want) in cases {
            let got = bytes.withUnsafeBytes { ExtensionRule.extensionOf(nameBytes: $0) }
            XCTAssertEqual(got, want, "\(bytes)")
        }
    }

    /// The palette: 12 slots by bytes, one shared "other" slot for the rest, frozen.
    func testPaletteRanksTwelveSlotsAndSharesTheRest() {
        let names = [""] + (1 ... 15).map { "e\($0)" }
        let tree = FileTree(rootName: "/p", extensions: names, reserveNodes: 64)
        tree.beginChildren(of: 0)
        for i in 1 ... 15 {
            // Extension i holds i * 1000 bytes in total, split over two files.
            tree.appendChild(name: Array("a.e\(i)".utf8), isDirectory: false, size: UInt64(i * 400), ext: UInt16(i), mtime: 1)
            tree.appendChild(name: Array("b.e\(i)".utf8), isDirectory: false, size: UInt64(i * 600), ext: UInt16(i), mtime: 1)
        }
        tree.appendChild(name: Array("none".utf8), isDirectory: false, size: 1, ext: 0, mtime: 1)
        tree.endChildren()
        tree.rollUp()
        tree.finalize()
        let stats = tree.extensionStats!
        XCTAssertEqual(stats.ranked.first, 15)
        XCTAssertEqual(stats.files[3], 2)
        XCTAssertEqual(stats.bytes[3], 3_000)
        XCTAssertEqual(stats.bytes[0], 1)
        for (rank, id) in stats.ranked.enumerated() {
            XCTAssertEqual(Int(stats.paletteSlot[Int(id)]), min(rank, 12), "extension \(id) at rank \(rank)")
        }
        XCTAssertEqual(stats.paletteSlot[15], 0)
        XCTAssertEqual(stats.paletteSlot[4], 11)
        XCTAssertEqual(stats.paletteSlot[3], 12, "ranks past 12 share the other slot")
        XCTAssertEqual(stats.paletteSlot[1], 12)
    }
}
