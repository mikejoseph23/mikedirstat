import DirStatCore
import SwiftUI

/// The extension list pane (top right), shown once the tree is loaded. Placeholder until
/// Milestone 11 replaces this file: it lists the top extensions by bytes from the final
/// `ExtensionStats`. While scanning, the shell shows its own placeholder instead (P1-06).
public struct ExtensionsPane: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        if let tree = app.tree, let stats = tree.extensionStats {
            let fmt = app.formatter
            let ranked = Array(stats.ranked.prefix(200))
            List(ranked, id: \.self) { e in
                HStack(spacing: 8) {
                    Text(tree.extensionTable.name(e).isEmpty ? ExtensionTable.noExtensionName : tree.extensionTable.name(e))
                        .fontWeight(app.selection.passiveExtension == e ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Text(fmt.string(stats.bytes[Int(e)])).monospacedDigit().foregroundStyle(.secondary)
                    Text(fmt.count(Int(stats.files[Int(e)]))).monospacedDigit().foregroundStyle(.tertiary)
                        .frame(minWidth: 48, alignment: .trailing)
                }
                .contentShape(Rectangle())
                .onTapGesture { app.selection.toggleHighlight(e, origin: .extensionList) }
                .listRowBackground(app.selection.highlightedExtension == e ? Color.accentColor.opacity(0.18) : Color.clear)
            }
            .listStyle(.inset)
        } else {
            Color.clear
        }
    }
}
