import Darwin
import Foundation
import XCTest
@testable import DirStatCore

/// Private attached copies of the fixture images for automated tests (P1-60).
///
/// Tests never touch the fixed `/Volumes/MDSFixture` name, which is reserved for hands-on use.
/// `scripts/make-fixtures.sh --attach DIR` clones the images and attaches the copy at `DIR` with
/// `-nobrowse` (the nested image at `DIR/nested/mnt`). Every attach is detached in the test
/// class's `tearDown()` (which XCTest runs after failures too) and by an `atexit` backstop.
/// A crash that skips both leaves a copy behind: `make-fixtures.sh --clean` removes it.
final class FixtureHost: @unchecked Sendable {
    static let shared = FixtureHost()

    private let lock = NSLock()
    private var mainMount: String?
    private var fatMount: String?
    private var atexitRegistered = false

    /// Repository root, from this file's location (`Tests/DirStatCoreTests/FixtureSupport.swift`).
    static let repoRoot: String = {
        var u = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 3 { u.deleteLastPathComponent() }
        return u.path
    }()

    static var script: String { repoRoot + "/scripts/make-fixtures.sh" }

    /// The folder holding the fixture images: `MDS_FIXTURE_DIR`, else `build/fixtures` of this
    /// checkout or of a parent checkout (a worktree lives inside the main repo).
    static let imageDirectory: String? = {
        if let e = ProcessInfo.processInfo.environment["MDS_FIXTURE_DIR"], !e.isEmpty {
            return FileManager.default.fileExists(atPath: e + "/fixture.dmg") ? e : nil
        }
        var dir = repoRoot
        for _ in 0 ..< 6 {
            let c = dir + "/build/fixtures"
            if FileManager.default.fileExists(atPath: c + "/fixture.dmg") { return c }
            dir = (dir as NSString).deletingLastPathComponent
            if dir == "/" || dir.isEmpty { break }
        }
        return nil
    }()

    /// Skips the test with a clear message when the fixtures cannot be used.
    static func requireAvailable() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") else {
            throw XCTSkip("hdiutil is not available on this machine; fixture image tests skipped")
        }
        guard imageDirectory != nil else {
            throw XCTSkip("fixture images not found; run ./scripts/make-fixtures.sh once to build them (or set MDS_FIXTURE_DIR)")
        }
    }

    struct Output { var status: Int32; var out: String; var err: String }

    static func runScript(_ args: [String]) throws -> Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script] + args
        var env = ProcessInfo.processInfo.environment
        if let d = imageDirectory { env["MDS_FIXTURE_DIR"] = d }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        // Both pipes are small here; read stdout first, then stderr, then wait.
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Output(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
    }

    private static func freshMountPoint(_ tag: String) -> String {
        let tmp = FileManager.default.temporaryDirectory.path
        let real = realpath(tmp, nil)!
        defer { free(real) }
        return String(cString: real) + "/mds-fixture-\(tag)-\(UUID().uuidString.prefix(8))"
    }

    private func registerExitBackstop() {
        guard !atexitRegistered else { return }
        atexitRegistered = true
        atexit { FixtureHost.shared.detachAll() }
    }

    /// Mount point of a private copy of the main fixture (nested image at `<mount>/nested/mnt`).
    func main() throws -> String {
        try FixtureHost.requireAvailable()
        lock.lock()
        defer { lock.unlock() }
        if let m = mainMount { return m }
        let dir = FixtureHost.freshMountPoint("main")
        registerExitBackstop()
        mainMount = dir  // registered first so a half-finished attach is still detached
        let r = try FixtureHost.runScript(["--attach", dir])
        guard r.status == 0 else { throw FixtureError.attachFailed(r.err) }
        return dir
    }

    /// Mount point of a private copy of the exFAT image.
    func exFAT() throws -> String {
        try FixtureHost.requireAvailable()
        lock.lock()
        defer { lock.unlock() }
        if let m = fatMount { return m }
        let dir = FixtureHost.freshMountPoint("fat")
        registerExitBackstop()
        fatMount = dir
        let r = try FixtureHost.runScript(["--attach-fat", dir])
        guard r.status == 0 else { throw FixtureError.attachFailed(r.err) }
        return dir
    }

    /// Detaches every copy this process attached. Safe to call repeatedly.
    func detachAll() {
        lock.lock()
        let mounts = [mainMount, fatMount].compactMap { $0 }
        mainMount = nil
        fatMount = nil
        lock.unlock()
        for m in mounts {
            _ = try? FixtureHost.runScript(["--detach", m])
            rmdir(m)
        }
    }

    enum FixtureError: Error, CustomStringConvertible {
        case attachFailed(String)
        case noGroundTruth
        var description: String {
            switch self {
            case .attachFailed(let s): return "make-fixtures.sh --attach failed: \(s)"
            case .noGroundTruth: return "make-fixtures.sh --expected printed no ground truth"
            }
        }
    }
}

/// The ground truth recorded when the fixture was built, read through
/// `./scripts/make-fixtures.sh --expected` (never a hand-copied number).
struct FixtureGroundTruth {
    /// Per case folder: sum of `st_blocks` over every inode once, in KiB (equals `du` wherever
    /// `du` can reach, and counts the deep path that `du` cannot).
    var statKiB: [String: Int] = [:]
    var duKiB: [String: Int] = [:]

    init() throws {
        let r = try FixtureHost.runScript(["--expected"])
        var inTable = false
        for line in r.out.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.first == "case" { inTable = true; continue }
            guard inTable else { continue }
            if parts.first?.hasPrefix("TOTAL") == true { break }
            guard parts.count == 4, let du = Int(parts[2]), let st = Int(parts[3]) else { continue }
            duKiB[String(parts[0])] = du
            statKiB[String(parts[0])] = st
        }
        guard !statKiB.isEmpty else { throw FixtureHost.FixtureError.noGroundTruth }
    }

    /// What a scan of the volume root must total: every case except `nested`, whose mount is
    /// never entered (P1-39), in bytes.
    var scannedVolumeBytes: UInt64 {
        UInt64(statKiB.filter { $0.key != "nested" }.values.reduce(0, +)) * 1024
    }
}

/// `du -sk` of a path, in KiB, as an independent ground truth.
func duKiB(_ path: String) -> Int? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
    p.arguments = ["-sk", path]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(whereSeparator: { $0 == "\t" || $0 == " " }).first.flatMap { Int($0) }
}

/// Allocated bytes of one file or symlink, from `lstat` (`st_blocks` x 512).
func allocatedBytes(ofPath path: String) -> UInt64? {
    var st = stat()
    guard lstat(path, &st) == 0 else { return nil }
    return UInt64(st.st_blocks) * 512
}

/// Raw directory entry names (bytes) of one folder, from `readdir`, no normalization.
func rawEntryNames(_ path: String) -> [[UInt8]] {
    guard let d = opendir(path) else { return [] }
    defer { closedir(d) }
    var out: [[UInt8]] = []
    while let e = readdir(d) {
        let name = withUnsafeBytes(of: e.pointee.d_name) { Array($0.prefix { $0 != 0 }) }
        if name == [0x2E] || name == [0x2E, 0x2E] { continue }
        out.append(name)
    }
    return out
}
