import CryptoKit
import XCTest
@testable import DirStatRelease

final class UpdateFeedOverrideTests: XCTestCase {
    func testUnsetMeansNoOverride() {
        XCTAssertEqual(UpdateFeedOverride.evaluate(nil), .none)
        XCTAssertEqual(UpdateFeedOverride.evaluate(""), .none)
        XCTAssertEqual(UpdateFeedOverride.evaluate("   "), .none)
    }

    func testLoopbackHostsAreHonored() {
        for url in [
            "http://127.0.0.1:8999/appcast.xml",
            "http://localhost/appcast.xml",
            "https://localhost:8443/appcast.xml",
            "http://[::1]:8000/appcast.xml",
            "HTTP://LOCALHOST:8000/appcast.xml",
        ] {
            XCTAssertEqual(UpdateFeedOverride.evaluate(url), .use(url), url)
        }
    }

    func testEveryOtherHostIsIgnored() {
        for url in [
            "https://www.iadev.net/mikedirstat/appcast.xml",
            "http://localhost.evil.example/appcast.xml",
            "http://localhost@evil.example/appcast.xml",
            "http://evil.example/?h=localhost",
            "http://127.0.0.2/appcast.xml",
            "http://0.0.0.0/appcast.xml",
            "http://[::2]/appcast.xml",
            "file:///tmp/appcast.xml",
            "ftp://localhost/appcast.xml",
            "localhost/appcast.xml",
            "not a url at all",
        ] {
            guard case .ignored = UpdateFeedOverride.evaluate(url) else {
                return XCTFail("\(url) should be ignored")
            }
        }
    }
}

final class UpdatePolicyTests: XCTestCase {
    func testDevBuildsNeverCheck() {
        XCTAssertFalse(UpdatePolicy.updatesEnabled(bundleIdentifier: nil, info: nil))
        XCTAssertFalse(UpdatePolicy.updatesEnabled(bundleIdentifier: "", info: nil))
        XCTAssertFalse(UpdatePolicy.updatesEnabled(bundleIdentifier: "com.interappdev.mikedirstat.dev", info: [:]))
        XCTAssertFalse(UpdatePolicy.updatesEnabled(bundleIdentifier: "com.interappdev.mikedirstat",
                                                   info: ["MDSUpdatesDisabled": true]))
        XCTAssertFalse(UpdatePolicy.updatesEnabled(bundleIdentifier: "com.interappdev.mikedirstat",
                                                   info: ["MDSUpdatesDisabled": "YES"]))
    }

    func testReleaseBuildChecks() {
        XCTAssertTrue(UpdatePolicy.updatesEnabled(bundleIdentifier: "com.interappdev.mikedirstat", info: [:]))
        XCTAssertTrue(UpdatePolicy.updatesEnabled(bundleIdentifier: "com.interappdev.mikedirstat",
                                                  info: ["MDSUpdatesDisabled": false]))
    }
}

final class AppcastTests: XCTestCase {
    static let base = "https://www.iadev.net/mikedirstat/"

    func item(notes: ReleaseNotes = ReleaseNotes(format: .markdown, text: "# Hi\n\n- one\n- two\n")) -> AppcastItem {
        AppcastItem(
            productName: "MikeDirStat", shortVersion: "1.2.3", build: "42", minimumSystemVersion: "15.0",
            enclosureURL: Appcast.url(base: Self.base, file: "MikeDirStat-1.2.3-macos-universal.dmg"),
            length: 1234, edSignature: "c2ln+/==", releaseNotes: notes,
            pubDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    func testURLsAreBuiltFromTheBase() {
        XCTAssertEqual(Appcast.feedURL(base: "https://www.iadev.net/mikedirstat/"), "https://www.iadev.net/mikedirstat/appcast.xml")
        XCTAssertEqual(Appcast.feedURL(base: "https://www.iadev.net/mikedirstat"), "https://www.iadev.net/mikedirstat/appcast.xml")
        XCTAssertEqual(Appcast.url(base: "http://127.0.0.1:8999//", file: "a.dmg"), "http://127.0.0.1:8999/a.dmg")
    }

    func testRenderedFieldsParseBack() throws {
        let xml = Appcast.render(item(), base: Self.base)
        XCTAssertTrue(xml.contains("<link>https://www.iadev.net/mikedirstat/appcast.xml</link>"))
        XCTAssertTrue(xml.contains("xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\""))
        XCTAssertTrue(xml.contains("<pubDate>Fri, 15 Jan 2027 08:00:00 +0000</pubDate>"))
        let p = try Appcast.parse(Data(xml.utf8))
        XCTAssertEqual(p.itemCount, 1)
        XCTAssertEqual(p.build, "42")
        XCTAssertEqual(p.shortVersion, "1.2.3")
        XCTAssertEqual(p.minimumSystemVersion, "15.0")
        XCTAssertEqual(p.enclosureURL, "https://www.iadev.net/mikedirstat/MikeDirStat-1.2.3-macos-universal.dmg")
        XCTAssertEqual(p.length, "1234")
        XCTAssertEqual(p.edSignature, "c2ln+/==")
        XCTAssertEqual(p.enclosureType, "application/octet-stream")
        XCTAssertEqual(p.releaseNotesFormat, "markdown")
        XCTAssertEqual(p.releaseNotes, "# Hi\n\n- one\n- two\n")
    }

    func testHTMLNotesHaveNoFormatAttribute() throws {
        let xml = Appcast.render(item(notes: ReleaseNotes(format: .html, text: "<p>Hi</p>")), base: Self.base)
        XCTAssertFalse(xml.contains("sparkle:format"))
        let p = try Appcast.parse(Data(xml.utf8))
        XCTAssertEqual(p.releaseNotesFormat, "html")
        XCTAssertEqual(p.releaseNotes, "<p>Hi</p>")
    }

    func testEscaping() throws {
        var i = item(notes: ReleaseNotes(format: .html, text: "<p>a ]]> b & <c></p>"))
        i.productName = "Mike & \"Dir\" <Stat>"
        i.enclosureURL = "https://example.com/a.dmg?x=1&y='2'"
        let xml = Appcast.render(i, base: Self.base)
        XCTAssertTrue(xml.contains("<title>Mike &amp; &quot;Dir&quot; &lt;Stat&gt;</title>"))
        XCTAssertTrue(xml.contains("url=\"https://example.com/a.dmg?x=1&amp;y=&apos;2&apos;\""))
        let p = try Appcast.parse(Data(xml.utf8))
        XCTAssertEqual(p.enclosureURL, "https://example.com/a.dmg?x=1&y='2'")
        XCTAssertEqual(p.releaseNotes, "<p>a ]]> b & <c></p>", "a literal ]]> survives the CDATA split")
    }

    func testNotesLoadByExtension() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "# x".write(to: dir.appendingPathComponent("1.0.0.md"), atomically: true, encoding: .utf8)
        try "<p>x</p>".write(to: dir.appendingPathComponent("1.0.0.html"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("1.0.0.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try ReleaseNotes.load(from: dir.appendingPathComponent("1.0.0.md")).format, .markdown)
        XCTAssertEqual(try ReleaseNotes.load(from: dir.appendingPathComponent("1.0.0.html")).format, .html)
        XCTAssertThrowsError(try ReleaseNotes.load(from: dir.appendingPathComponent("1.0.0.txt")))
    }

    func testMalformedFeedThrows() {
        XCTAssertThrowsError(try Appcast.parse(Data("<rss><channel><item>".utf8)))
        XCTAssertThrowsError(try Appcast.parse(Data("<html/>".utf8)))
    }

    /// Info.plist's SUFeedURL must be PUBLIC_BASE_URL + appcast.xml, the URL
    /// stage-release.sh publishes the appcast at.
    func testInfoPlistFeedMatchesPublicBaseURL() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let common = try String(contentsOf: root.appendingPathComponent("scripts/release-common.sh"), encoding: .utf8)
        let line = try XCTUnwrap(common.split(separator: "\n").first { $0.hasPrefix("PUBLIC_BASE_URL=") })
        let base = line.dropFirst("PUBLIC_BASE_URL=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let plistData = try Data(contentsOf: root.appendingPathComponent("Sources/MikeDirStat/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["SUFeedURL"] as? String, Appcast.feedURL(base: base))
        XCTAssertEqual(plist["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(plist["SUScheduledCheckInterval"] as? Int, 14400)
        XCTAssertNil(plist["SUAllowsAutomaticUpdates"], "SUAllowsAutomaticUpdates stays at Sparkle's default")
        let key = try XCTUnwrap(plist["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)
        XCTAssertNil(plist["NSAppTransportSecurity"], "a release build never ships an ATS exception")
    }
}

final class ReleaseCheckTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()
    let dmg = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let base = "https://www.iadev.net/mikedirstat/"
    let dmgName = "MikeDirStat-1.2.3-macos-universal.dmg"

    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func info() -> [String: Any] {
        ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42",
         "LSMinimumSystemVersion": "15.0", "SUPublicEDKey": publicKey]
    }

    func appcast(signing data: Data? = nil, with signer: Curve25519.Signing.PrivateKey? = nil,
                 edit: (inout AppcastItem) -> Void = { _ in }) throws -> Appcast.Parsed {
        let sig = try (signer ?? key).signature(for: data ?? dmg).base64EncodedString()
        var item = AppcastItem(
            productName: "MikeDirStat", shortVersion: "1.2.3", build: "42", minimumSystemVersion: "15.0",
            enclosureURL: Appcast.url(base: base, file: dmgName), length: dmg.count, edSignature: sig,
            releaseNotes: ReleaseNotes(format: .markdown, text: "Notes"), pubDate: Date()
        )
        edit(&item)
        return try Appcast.parse(Data(Appcast.render(item, base: base).utf8))
    }

    func expectation(length: Int? = nil) throws -> AppcastExpectation {
        try AppcastExpectation.from(info: info(), dmgFileName: dmgName, dmgLength: length ?? dmg.count, base: base)
    }

    func testMatchingAppcastPasses() throws {
        XCTAssertEqual(ReleaseCheck.problems(try appcast(), expected: try expectation(), archive: dmg), [])
    }

    func testEachMismatchFails() throws {
        let e = try expectation()
        func fails(_ edit: (inout AppcastItem) -> Void, _ needle: String, line: UInt = #line) throws {
            let p = ReleaseCheck.problems(try appcast(edit: edit), expected: e, archive: dmg)
            XCTAssertTrue(p.contains { $0.contains(needle) }, "\(p)", line: line)
        }
        try fails({ $0.build = "41" }, "sparkle:version")
        try fails({ $0.shortVersion = "1.2.2" }, "shortVersionString")
        try fails({ $0.minimumSystemVersion = "14.0" }, "minimumSystemVersion")
        try fails({ $0.enclosureURL = "https://iadev.net/mikedirstat/\(self.dmgName)" }, "enclosure url")
        try fails({ $0.enclosureURL = Appcast.url(base: self.base, file: "MikeDirStat-1.2.2-macos-universal.dmg") }, "enclosure url")
        try fails({ $0.length = self.dmg.count - 1 }, "enclosure length")
        try fails({ $0.edSignature = "" }, "no sparkle:edSignature")
        try fails({ $0.releaseNotes.text = "  " }, "no release notes")
    }

    func testTamperedDMGFailsTheSignature() throws {
        var tampered = dmg
        tampered[100] ^= 0x01
        let p = ReleaseCheck.problems(try appcast(), expected: try expectation(), archive: tampered)
        XCTAssertEqual(p, ["sparkle:edSignature does not verify against the app's SUPublicEDKey"])
    }

    func testSignatureFromAnotherKeyFails() throws {
        let p = ReleaseCheck.problems(try appcast(with: Curve25519.Signing.PrivateKey()), expected: try expectation(), archive: dmg)
        XCTAssertEqual(p, ["sparkle:edSignature does not verify against the app's SUPublicEDKey"])
    }

    func testTwoItemsFail() throws {
        let one = try appcast()
        var two = one
        two.itemCount = 2
        XCTAssertTrue(ReleaseCheck.problems(two, expected: try expectation(), archive: dmg).contains { $0.contains("latest release only") })
    }

    func testMissingPlistKeyThrows() {
        var i = info()
        i["SUPublicEDKey"] = nil
        XCTAssertThrowsError(try AppcastExpectation.from(info: i, dmgFileName: dmgName, dmgLength: 1, base: base))
    }

    func testBadKeyAndSignatureAreReported() {
        XCTAssertEqual(ReleaseCheck.verifySignature("AAAA", publicKey: "not base64", data: dmg), .badKey)
        XCTAssertEqual(ReleaseCheck.verifySignature("AAAA", publicKey: publicKey, data: dmg), .badSignature)
    }

    /// A real `sign_update --account mikedirstat` signature (of "hello\n")
    /// verifies with CryptoKit against the app's SUPublicEDKey: the staging
    /// check and Sparkle agree on the format.
    func testSparkleSignUpdateSignatureVerifies() {
        let sig = "tHzVkyfOVqxuQEXZKpysFEzLOdNAUV+87MmSxOhtieCC2EBqyc+IHM3OYna2IJ60cT2jba+XuVjtCoF23f0oCA=="
        let pub = "qzOMZRMvJj7oZmTUjJx4ofgzBVUiq/wORTmkXxWuy7E="
        XCTAssertEqual(ReleaseCheck.verifySignature(sig, publicKey: pub, data: Data("hello\n".utf8)), .valid)
        XCTAssertEqual(ReleaseCheck.verifySignature(sig, publicKey: pub, data: Data("hello!".utf8)), .invalid)
    }
}
