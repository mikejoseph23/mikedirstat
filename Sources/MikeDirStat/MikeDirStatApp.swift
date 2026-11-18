import DirStatUI
import SwiftUI

@main
struct MikeDirStatApp: App {
    @State private var app = AppState()

    var body: some Scene {
        Window("MikeDirStat", id: "main") {
            MainWindowView()
                .environment(app)
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            ShellCommands(app: app)
            ActionCommands(app: app)
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}
