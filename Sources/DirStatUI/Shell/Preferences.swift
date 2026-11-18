import DirStatCore
import Foundation
import Observation

/// User preferences shared by the main window and the Settings window. Changes apply live:
/// every view that formats a size reads `AppState.formatter`, which follows `units`.
@MainActor
@Observable
public final class Preferences {
    public static let unitsKey = "sizeUnits"
    public static let fdaSheetShownKey = "fullDiskAccessSheetShown"
    public static let logicalTooltipKey = "showsLogicalSizeTooltip"
    public static let lightingKey = "treemapLighting"
    public static let launchLocationAlertShownKey = "launchLocationAlertShown"

    /// The default treemap lighting intensity (WinDirStat's cushions).
    public static let defaultLighting = 1.0

    @ObservationIgnored let defaults: UserDefaults

    public var units: SizeUnits {
        didSet { defaults.set(units.rawValue, forKey: Preferences.unitsKey) }
    }

    /// The Size column's tooltip lists the on-disk and logical sizes (Settings, P1-52). When
    /// off, the tooltip keeps only its notes (lower bound, hard link, clone).
    public var showsLogicalSizeTooltip: Bool {
        didSet { defaults.set(showsLogicalSizeTooltip, forKey: Preferences.logicalTooltipKey) }
    }

    /// Treemap lighting intensity, `CushionParams.lightingRange` (0 flat, 1 default, 2 strong).
    public var treemapLighting: Double {
        didSet {
            let clamped = Preferences.clampLighting(treemapLighting)
            if clamped != treemapLighting { treemapLighting = clamped; return }
            defaults.set(treemapLighting, forKey: Preferences.lightingKey)
        }
    }

    /// "Move MikeDirStat to Applications" was answered with Continue Anyway (P1-37).
    public var launchLocationAlertShown: Bool {
        didSet { defaults.set(launchLocationAlertShown, forKey: Preferences.launchLocationAlertShownKey) }
    }

    /// The first-run Full Disk Access sheet has been shown (it is shown once, P1-32).
    public var fullDiskAccessSheetShown: Bool {
        didSet { defaults.set(fullDiskAccessSheetShown, forKey: Preferences.fdaSheetShownKey) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        units = SizeUnits(rawValue: defaults.string(forKey: Preferences.unitsKey) ?? "") ?? .decimal
        fullDiskAccessSheetShown = defaults.bool(forKey: Preferences.fdaSheetShownKey)
        showsLogicalSizeTooltip = defaults.object(forKey: Preferences.logicalTooltipKey) as? Bool ?? true
        treemapLighting = Preferences.clampLighting(defaults.object(forKey: Preferences.lightingKey) as? Double
            ?? Preferences.defaultLighting)
        launchLocationAlertShown = defaults.bool(forKey: Preferences.launchLocationAlertShownKey)
    }

    static func clampLighting(_ v: Double) -> Double {
        guard v.isFinite else { return defaultLighting }
        return min(max(v, CushionParams.lightingRange.lowerBound), CushionParams.lightingRange.upperBound)
    }
}

/// A short list of recently scanned roots, most recent first (P1-51).
@MainActor
@Observable
public final class RecentRoots {
    public static let key = "recentRoots"
    public static let limit = 6

    public struct Entry: Sendable, Equatable, Identifiable {
        public let path: String
        /// False when nothing exists at the path any more: shown dimmed, removed when clicked.
        public let exists: Bool
        public var id: String { path }
        public var name: String { path == "/" ? "/" : (path as NSString).lastPathComponent }
    }

    @ObservationIgnored let defaults: UserDefaults
    public private(set) var paths: [String]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paths = defaults.stringArray(forKey: RecentRoots.key) ?? []
    }

    /// The entries with an existence check (cheap `stat` per entry; called when the start
    /// screen renders).
    public var entries: [Entry] {
        paths.map { p in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue
            return Entry(path: p, exists: exists)
        }
    }

    public func add(_ path: String) {
        var list = paths.filter { $0 != path }
        list.insert(path, at: 0)
        paths = Array(list.prefix(RecentRoots.limit))
        defaults.set(paths, forKey: RecentRoots.key)
    }

    public func remove(_ path: String) {
        paths.removeAll { $0 == path }
        defaults.set(paths, forKey: RecentRoots.key)
    }
}
