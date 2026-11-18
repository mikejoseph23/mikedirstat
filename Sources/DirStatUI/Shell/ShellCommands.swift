import SwiftUI

/// Menu bar commands: New Scan (Command-N), Choose Folder (Command-O), Rescan (Command-R) and
/// Stop Scan (Command-Period). Bare Escape never stops a scan (P1-10). The standard window,
/// edit and help menus come from SwiftUI.
public struct ShellCommands: Commands {
    let app: AppState

    public init(app: AppState) {
        self.app = app
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Scan…") { app.showNewScan() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Choose Folder…") { app.chooseFolder() }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu("Scan") {
            Button("Rescan") { app.rescan() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!app.canRescan)
            Button("Stop Scan") { app.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!app.canStop)
        }
    }
}
