import AppKit
import SwiftUI

/// Menu bar commands: New Scan (Command-N), Choose Folder (Command-O), Rescan (Shift-Command-R;
/// Command-R is Reveal in Finder, Milestone 13) and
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
        CommandMenu(Text("Scan", comment: "Title of the Scan menu in the menu bar (noun).")) {
            Button("Rescan") { app.rescan() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!app.canRescan)
            Button("Stop Scan") { app.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!app.canStop)
        }
        // Help: there is no help book, so the default "MikeDirStat Help" item (which only
        // says help is unavailable) is replaced with what a user looks for there.
        CommandGroup(replacing: .help) {
            Button("MikeDirStat Website") { NSWorkspace.shared.open(AboutPanel.websiteURL) }
            Button("Full Disk Access Settings…") { FullDiskAccessProbe.openSystemSettings() }
        }
    }
}
