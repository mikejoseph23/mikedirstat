import AppKit
import SwiftUI

/// **About MikeDirStat** in the app menu: the standard About panel (icon, name, version and
/// build from Info.plist, copyright) with a short credits block. Check for Updates… stays
/// right after it (`UpdateCommands` places itself after `.appInfo`).
public struct AboutCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About MikeDirStat") { AboutPanel.show() }
        }
    }
}

@MainActor
public enum AboutPanel {
    public static let websiteURL = URL(string: "https://www.iadev.net/mikedirstat/")!

    public static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits()])
        NSApp.activate()
    }

    /// The credits block, centered, in the panel's small system font.
    static func credits() -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 6
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: center,
        ]
        let s = NSMutableAttributedString(string: creditsText + "\n", attributes: body)
        var link = body
        link[.link] = websiteURL
        s.append(NSAttributedString(string: "www.iadev.net/mikedirstat", attributes: link))
        return s
    }

    static let creditsText = [
        String(localized: "See what takes up the space: a live directory tree, a cushion-shaded treemap and a file type list.",
               bundle: .l10n, comment: "About panel, first credits line: what the app does."),
        String(localized: "Cushion treemaps after van Wijk and van de Wetering, in the style of WinDirStat.",
               bundle: .l10n, comment: "About panel, second credits line. Van Wijk and van de Wetering are the authors of the cushion treemap paper; WinDirStat is a Windows app."),
    ].joined(separator: "\n")
}
