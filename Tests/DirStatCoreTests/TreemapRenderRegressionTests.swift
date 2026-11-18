import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DirStatCore

/// Renderer regression (Milestone 12): a small fixed tree is rendered offscreen and compared
/// with a committed reference image. Regenerate the reference after an intended change to the
/// shading, palette or layout with `MDS_UPDATE_REFERENCE=1 swift test --filter TreemapRenderRegressionTests`
/// and review the new PNG by eye before committing it.
final class TreemapRenderRegressionTests: XCTestCase {
    static let width = 160, height = 100

    /// A fixed tree built from arithmetic only (no random generator), so the reference does not
    /// move when the synthetic generator changes.
    static func fixedTree() -> FileTree {
        let exts = ["(no extension)", "mov", "jpg", "swift", "txt", "zip", "dat", "pdf", "o", "json", "log", "png", "mp3", "app"]
        let t = FileTree(rootName: "fixed", extensions: exts, reserveNodes: 256)
        // Root: six folders and four files.
        t.beginChildren(of: 0)
        var dirs: [NodeID] = []
        for k in 0 ..< 6 { dirs.append(t.appendChild(name: Array("dir\(k)".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0)) }
        for k in 0 ..< 4 {
            t.appendChild(name: Array("top\(k)".utf8), isDirectory: false, size: UInt64(40_000 + k * 13_000), ext: UInt16(1 + k), mtime: 0)
        }
        t.endChildren()
        var nested: [NodeID] = []
        for (k, d) in dirs.enumerated() {
            t.beginChildren(of: d)
            let files = 4 + k * 2
            for j in 0 ..< files {
                let size = UInt64(((j * 7919 + k * 104_729) % 977 + 23) * 100)
                t.appendChild(name: Array("f\(j)".utf8), isDirectory: false, size: size, ext: UInt16(1 + (j + k) % 13), mtime: 0)
            }
            nested.append(t.appendChild(name: Array("sub".utf8), isDirectory: true, size: 0, ext: 0, mtime: 0))
            t.endChildren()
        }
        for (k, d) in nested.enumerated() {
            t.beginChildren(of: d)
            for j in 0 ..< 3 {
                t.appendChild(name: Array("g\(j)".utf8), isDirectory: false, size: UInt64((j + 1) * (k + 2) * 3_100), ext: UInt16(2 + (j * 3 + k) % 11), mtime: 0)
            }
            t.endChildren()
        }
        t.rollUp()
        t.finalize()
        return t
    }

    static func render() -> CGImage {
        let tree = fixedTree()
        guard case .frame(let f) = TreemapPipeline.render(
            tree: tree, order: tree.sizeOrder, palette: TreemapPalette(tree: tree),
            request: TreemapRequest(root: 0, width: width, height: height, parallel: false)) else { fatalError("no frame") }
        return f.image
    }

    /// RGBA8 bytes of an image, drawn into an sRGB context.
    static func pixels(of image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        data.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return data
    }

    static var referenceURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/treemap-reference-160x100.png")
    }

    func testFixedTreeRendersLikeTheCommittedReference() throws {
        let image = Self.render()
        XCTAssertEqual(image.width, Self.width)
        XCTAssertEqual(image.height, Self.height)

        if ProcessInfo.processInfo.environment["MDS_UPDATE_REFERENCE"] == "1" {
            try FileManager.default.createDirectory(at: Self.referenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(Self.referenceURL as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            print("wrote \(Self.referenceURL.path)")
            return
        }

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(Self.referenceURL as CFURL, nil), "missing reference image \(Self.referenceURL.path)")
        let reference = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(reference.width, Self.width)
        XCTAssertEqual(reference.height, Self.height)
        let a = Self.pixels(of: image), b = Self.pixels(of: reference)
        XCTAssertEqual(a.count, b.count)
        // Tolerance: at most 0.5 percent of the pixels may differ by more than 8 levels in a
        // channel (a tile edge moving by a pixel), and none by more than 40.
        var maxDiff = 0, big = 0
        for p in 0 ..< a.count / 4 {
            var d = 0
            for c in 0 ..< 3 { d = max(d, abs(Int(a[p * 4 + c]) - Int(b[p * 4 + c]))) }
            maxDiff = max(maxDiff, d)
            if d > 8 { big += 1 }
        }
        XCTAssertLessThanOrEqual(big, a.count / 4 / 200, "\(big) pixels differ visibly from the reference (max channel difference \(maxDiff))")
        XCTAssertLessThanOrEqual(maxDiff, 40, "max channel difference \(maxDiff)")
    }

    func testRenderingTwiceGivesIdenticalPixels() {
        XCTAssertEqual(Self.pixels(of: Self.render()), Self.pixels(of: Self.render()))
    }

    func testTheFixtureHasManyShadedColors() {
        // Guards the fixture itself: a flat or blank render would still match a flat reference.
        let p = Self.pixels(of: Self.render())
        var colors = Set<UInt32>()
        for i in 0 ..< p.count / 4 { colors.insert(UInt32(p[i * 4]) << 16 | UInt32(p[i * 4 + 1]) << 8 | UInt32(p[i * 4 + 2])) }
        XCTAssertGreaterThan(colors.count, 300)
    }

    func testOverlapHelperDetectsOverlaps() {
        func r(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> TreemapRect {
            TreemapRect(x: x, y: y, w: w, h: h, s2x: 0, s1x: 0, s2y: 0, s1y: 0, node: 0, ext: 0, kind: .file)
        }
        XCTAssertEqual(TreemapInvariantTests.overlaps([r(0, 0, 10, 10), r(10, 0, 10, 10), r(0, 10, 20, 5)]), 0)
        XCTAssertEqual(TreemapInvariantTests.overlaps([r(0, 0, 10, 10), r(9, 9, 10, 10)]), 1)
        XCTAssertEqual(TreemapInvariantTests.overlaps([r(0, 0, 10, 10), r(2, 2, 3, 3)]), 1)
    }
}
