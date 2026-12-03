import Combine
import DirStatRelease
import DirStatUI
import Foundation
import os
import Sparkle
import SwiftUI

private let log = Logger(subsystem: "com.interappdev.mikedirstat", category: "update")

/// Owns Sparkle's standard updater. Sparkle's own scheduler runs the checks
/// (`SUEnableAutomaticChecks`, `SUScheduledCheckInterval` in Info.plist); there
/// is no timer of ours.
///
/// A dev build (no bundle ID, bundle ID ending in `.dev`, or `MDSUpdatesDisabled`
/// set by `make-app.sh`) never starts the updater, so it never checks and never
/// offers to replace itself with a release. Its menu item stays disabled.
///
/// Quitting for an install goes through `NSApp.terminate`, the same path as
/// Quit: an in-progress scan is in memory only and is simply dropped.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = false

    private let controller: SPUStandardUpdaterController?
    private let delegate = UpdaterDelegate()

    init() {
        let bundle = Bundle.main
        guard UpdatePolicy.updatesEnabled(bundleIdentifier: bundle.bundleIdentifier, info: bundle.infoDictionary) else {
            log.notice("Updates are off in this build (\(bundle.bundleIdentifier ?? "no bundle ID", privacy: .public)): dev builds never check.")
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

/// The localhost-only dev feed override, through Sparkle's delegate.
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? {
        switch UpdateFeedOverride.evaluate(UserDefaults.standard.string(forKey: UpdateFeedOverride.defaultsKey)) {
        case .none:
            return nil
        case .use(let url):
            log.notice("Using the dev update feed \(url, privacy: .public)")
            return url
        case .ignored(let reason):
            log.error("Ignoring \(UpdateFeedOverride.defaultsKey, privacy: .public): \(reason, privacy: .public)")
            return nil
        }
    }
}

/// **Check for Updates…** in the app menu, after About.
struct UpdateCommands: Commands {
    let updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton(updater: updater)
        }
    }
}

private struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Button(String(localized: "Check for Updates…", bundle: .l10n, comment: "App menu item, after About MikeDirStat.")) {
            updater.checkForUpdates()
        }
            .disabled(!updater.canCheckForUpdates)
    }
}
