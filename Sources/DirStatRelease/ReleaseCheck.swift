import CryptoKit
import Foundation

/// What a staged appcast must say, taken from the staged DMG and the app's
/// Info.plist (never from the appcast itself).
public struct AppcastExpectation: Equatable, Sendable {
    public var shortVersion: String
    public var build: String
    public var minimumSystemVersion: String
    public var enclosureURL: String
    public var length: Int
    /// `SUPublicEDKey` baked into the staged app.
    public var publicEDKey: String

    public init(shortVersion: String, build: String, minimumSystemVersion: String,
                enclosureURL: String, length: Int, publicEDKey: String) {
        self.shortVersion = shortVersion
        self.build = build
        self.minimumSystemVersion = minimumSystemVersion
        self.enclosureURL = enclosureURL
        self.length = length
        self.publicEDKey = publicEDKey
    }

    /// Builds the expectation from the staged app's Info.plist and the DMG.
    public static func from(info: [String: Any], dmgFileName: String, dmgLength: Int, base: String) throws -> AppcastExpectation {
        func string(_ key: String) throws -> String {
            guard let v = info[key] as? String, !v.isEmpty else {
                throw AppcastError.invalid("the app's Info.plist has no \(key)")
            }
            return v
        }
        return AppcastExpectation(
            shortVersion: try string("CFBundleShortVersionString"),
            build: try string("CFBundleVersion"),
            minimumSystemVersion: try string("LSMinimumSystemVersion"),
            enclosureURL: Appcast.url(base: base, file: dmgFileName),
            length: dmgLength,
            publicEDKey: try string("SUPublicEDKey")
        )
    }
}

public enum ReleaseCheck {
    /// Every way the appcast disagrees with the DMG and the app. Empty means it
    /// is safe to stage. `archive` is the DMG's bytes; its Ed25519 signature
    /// must verify against the app's own public key, which is exactly the check
    /// an installed copy makes before it installs.
    public static func problems(_ a: Appcast.Parsed, expected e: AppcastExpectation, archive: Data) -> [String] {
        var p: [String] = []
        if a.itemCount != 1 { p.append("appcast has \(a.itemCount) items; it must list the latest release only") }
        if a.build != e.build { p.append("sparkle:version is \(a.build ?? "missing"), the app's CFBundleVersion is \(e.build)") }
        if a.shortVersion != e.shortVersion {
            p.append("sparkle:shortVersionString is \(a.shortVersion ?? "missing"), the app's version is \(e.shortVersion)")
        }
        if a.minimumSystemVersion != e.minimumSystemVersion {
            p.append("sparkle:minimumSystemVersion is \(a.minimumSystemVersion ?? "missing"), the app's LSMinimumSystemVersion is \(e.minimumSystemVersion)")
        }
        if a.enclosureURL != e.enclosureURL { p.append("enclosure url is \(a.enclosureURL ?? "missing"), expected \(e.enclosureURL)") }
        if a.length != String(e.length) { p.append("enclosure length is \(a.length ?? "missing"), the DMG is \(e.length) bytes") }
        if archive.count != e.length { p.append("the DMG read back as \(archive.count) bytes, expected \(e.length)") }
        if (a.releaseNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { p.append("appcast has no release notes") }
        if let sig = a.edSignature, !sig.isEmpty {
            switch verifySignature(sig, publicKey: e.publicEDKey, data: archive) {
            case .valid: break
            case .invalid: p.append("sparkle:edSignature does not verify against the app's SUPublicEDKey")
            case .badKey: p.append("the app's SUPublicEDKey is not a base64 Ed25519 public key")
            case .badSignature: p.append("sparkle:edSignature is not a base64 Ed25519 signature")
            }
        } else {
            p.append("enclosure has no sparkle:edSignature")
        }
        return p
    }

    public enum SignatureResult: Equatable, Sendable { case valid, invalid, badKey, badSignature }

    /// Sparkle's EdDSA signatures are plain Ed25519 over the archive bytes.
    public static func verifySignature(_ signature: String, publicKey: String, data: Data) -> SignatureResult {
        guard let keyBytes = Data(base64Encoded: publicKey), keyBytes.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes) else { return .badKey }
        guard let sigBytes = Data(base64Encoded: signature), sigBytes.count == 64 else { return .badSignature }
        return key.isValidSignature(sigBytes, for: data) ? .valid : .invalid
    }
}
