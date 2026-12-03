import DirStatUI
import SwiftUI

@main
struct MikeDirStatApp: App {
    @State private var app = AppState()
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        Window(Text(verbatim: "MikeDirStat"), id: "main") {
            MainWindowView()
                .environment(app)
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            AboutCommands()
            UpdateCommands(updater: updater)
            ToolbarCommands()
            ShellCommands(app: app)
            ActionCommands(app: app)
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}
