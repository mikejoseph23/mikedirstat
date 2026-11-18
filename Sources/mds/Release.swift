import ArgumentParser
import DirStatRelease
import Foundation

extension MDS {
    /// Appcast helpers for scripts/stage-release.sh. Nothing here signs or
    /// contacts a server: the signature comes from Sparkle's `sign_update`.
    struct Release: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "release",
            abstract: "Write and check the Sparkle appcast for a staged release.",
            subcommands: [AppcastCmd.self, CheckAppcast.self]
        )
    }
}

extension MDS.Release {
    struct AppcastCmd: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "appcast",
            abstract: "Write a one-item appcast for a DMG, using the app's Info.plist for versions."
        )

        @Option(help: "The DMG (its file name and length go in the enclosure).")
        var dmg: String

        @Option(help: "Info.plist of the app inside the DMG.")
        var appPlist: String

        @Option(help: "Release notes file (.md or .html).")
        var notes: String

        @Option(help: "Public folder URL (PUBLIC_BASE_URL).")
        var baseURL: String

        @Option(help: "Base64 Ed25519 signature of the DMG from sign_update.")
        var signature: String

        @Option(help: "Output path.")
        var out: String

        @Option(help: "Product name for titles.")
        var product: String = "MikeDirStat"

        func run() throws {
            let info = try readPlist(appPlist)
            let dmgURL = URL(fileURLWithPath: dmg)
            let length = try fileLength(dmgURL)
            let e = try AppcastExpectation.from(info: info, dmgFileName: dmgURL.lastPathComponent, dmgLength: length, base: baseURL)
            let item = AppcastItem(
                productName: product, shortVersion: e.shortVersion, build: e.build,
                minimumSystemVersion: e.minimumSystemVersion, enclosureURL: e.enclosureURL,
                length: length, edSignature: signature,
                releaseNotes: try ReleaseNotes.load(from: URL(fileURLWithPath: notes)), pubDate: Date()
            )
            try Data(Appcast.render(item, base: baseURL).utf8).write(to: URL(fileURLWithPath: out))
            print("wrote \(out): \(e.shortVersion) (build \(e.build)), enclosure \(e.enclosureURL), \(length) bytes")
        }
    }

    struct CheckAppcast: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "check-appcast",
            abstract: "Fail unless the appcast matches the DMG and the app (versions, URL, length, signature)."
        )

        @Option(help: "The appcast to check.")
        var appcast: String

        @Option(help: "The DMG the enclosure must describe.")
        var dmg: String

        @Option(help: "Info.plist of the app inside the DMG (versions and SUPublicEDKey).")
        var appPlist: String

        @Option(help: "Public folder URL (PUBLIC_BASE_URL).")
        var baseURL: String

        func run() throws {
            let info = try readPlist(appPlist)
            let dmgURL = URL(fileURLWithPath: dmg)
            let bytes = try Data(contentsOf: dmgURL, options: .mappedIfSafe)
            let e = try AppcastExpectation.from(info: info, dmgFileName: dmgURL.lastPathComponent, dmgLength: bytes.count, base: baseURL)
            let parsed = try Appcast.parse(Data(contentsOf: URL(fileURLWithPath: appcast)))
            let problems = ReleaseCheck.problems(parsed, expected: e, archive: bytes)
            if !problems.isEmpty {
                for p in problems { FileHandle.standardError.write(Data("ERROR: appcast: \(p)\n".utf8)) }
                throw ExitCode.failure
            }
            print("appcast matches: \(e.shortVersion) (build \(e.build)), \(e.enclosureURL), \(e.length) bytes, signature verifies against SUPublicEDKey")
        }
    }
}

private func readPlist(_ path: String) throws -> [String: Any] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        throw ValidationError("\(path) is not a property list dictionary")
    }
    return dict
}

private func fileLength(_ url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let n = attrs[.size] as? NSNumber else { throw ValidationError("cannot read the size of \(url.path)") }
    return n.intValue
}
