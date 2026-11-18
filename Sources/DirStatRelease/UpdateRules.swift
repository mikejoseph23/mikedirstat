import Foundation

/// The hidden dev feed override (`MDSUpdateFeedURL`).
///
/// Used only to test the update round trip against a local server:
///
///     open MikeDirStat.app --args -MDSUpdateFeedURL http://127.0.0.1:8999/appcast.xml
///
/// It is honored only for a loopback host, so a tampered preference can never
/// point an installed copy at a hostile feed.
public enum UpdateFeedOverride {
    public static let defaultsKey = "MDSUpdateFeedURL"

    /// Hosts the override may name. Compared after lowercasing and dropping
    /// IPv6 brackets.
    public static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    public enum Decision: Equatable, Sendable {
        /// No override set: use `SUFeedURL` from Info.plist.
        case none
        /// A loopback feed: use it instead of `SUFeedURL`.
        case use(String)
        /// Set but not allowed: ignored, with the reason for the log line.
        case ignored(reason: String)
    }

    public static func evaluate(_ raw: String?) -> Decision {
        guard let raw else { return .none }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return .none }
        guard let components = URLComponents(string: value) else {
            return .ignored(reason: "not a URL")
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return .ignored(reason: "scheme is not http or https")
        }
        guard var host = components.host?.lowercased(), !host.isEmpty else {
            return .ignored(reason: "no host")
        }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard loopbackHosts.contains(host) else {
            return .ignored(reason: "host \(host) is not localhost, 127.0.0.1 or ::1")
        }
        return .use(value)
    }
}

/// Whether this build may check for updates at all.
public enum UpdatePolicy {
    /// Info.plist key that `make-app.sh` sets on every non-release build.
    public static let disabledInfoKey = "MDSUpdatesDisabled"

    /// Updates are off for a build with no bundle ID (`swift run`), an ad hoc
    /// dev build (bundle ID ending in `.dev`), and any build `make-app.sh`
    /// marked as a dev build. A dev build must never offer to replace itself
    /// with a release.
    public static func updatesEnabled(bundleIdentifier: String?, info: [String: Any]?) -> Bool {
        guard let id = bundleIdentifier, !id.isEmpty else { return false }
        if id.hasSuffix(".dev") { return false }
        if let flag = info?[disabledInfoKey] {
            if let b = flag as? Bool, b { return false }
            if let s = flag as? String, ["1", "yes", "true"].contains(s.lowercased()) { return false }
        }
        return true
    }
}
