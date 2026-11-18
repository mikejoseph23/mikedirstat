import Foundation
import Observation

/// User preferences shared by the main window and the Settings window. Changes apply live:
/// every view that formats a size reads `AppState.formatter`, which follows `units`.
@MainActor
@Observable
public final class Preferences {
    public static let unitsKey = "sizeUnits"
    public static let fdaSheetShownKey = "fullDiskAccessSheetShown"

    @ObservationIgnored let defaults: UserDefaults

    public var units: SizeUnits {
        didSet { defaults.set(units.rawValue, forKey: Preferences.unitsKey) }
    }

    /// The first-run Full Disk Access sheet has been shown (it is shown once, P1-32).
    public var fullDiskAccessSheetShown: Bool {
        didSet { defaults.set(fullDiskAccessSheetShown, forKey: Preferences.fdaSheetShownKey) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        units = SizeUnits(rawValue: defaults.string(forKey: Preferences.unitsKey) ?? "") ?? .decimal
        fullDiskAccessSheetShown = defaults.bool(forKey: Preferences.fdaSheetShownKey)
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
